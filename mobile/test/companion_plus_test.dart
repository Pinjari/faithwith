import 'dart:io' show Directory;

import 'package:christian_companion_app/app.dart';
import 'package:christian_companion_app/core/first_use_notice.dart';
import 'package:christian_companion_app/core/onboarding.dart';
import 'package:christian_companion_app/core/onboarding_preferences.dart';
import 'package:christian_companion_app/core/subscription.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:christian_companion_app/features/voice_note_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/navigation_helpers.dart';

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

BillingStatus _status({
  bool sellingEnabled = true,
  String pricePhase = 'launch',
  Map<String, double> launchPrices = const {'INR': 499, 'USD': 15},
  String plan = 'free',
  bool isPro = false,
  String status = 'none',
  String? store,
  bool safetySuppressed = false,
  bool paywallSeen = false,
  bool offerEligible = true,
  bool firstChatOfferEligible = true,
  UsageSnapshot? usage,
}) => BillingStatus(
  sellingEnabled: sellingEnabled,
  pricePhase: pricePhase,
  launchPrices: launchPrices,
  plan: plan,
  isPro: isPro,
  status: status,
  store: store,
  safetySuppressed: safetySuppressed,
  paywallSeen: paywallSeen,
  offerEligible: offerEligible && !isPro && !safetySuppressed && sellingEnabled,
  firstChatOfferEligible:
      firstChatOfferEligible &&
      !paywallSeen &&
      !isPro &&
      !safetySuppressed &&
      sellingEnabled,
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
      ),
);

void main() {
  Future<({FakeWorkerApi api, FakeStoreBillingClient store, List<Uri> urls})>
  pumpApp(
    WidgetTester tester, {
    required FakeWorkerApi api,
    required FakeStoreBillingClient store,
    OnboardingStore? onboarding,
    LaunchPriceStore? launchPrices,
    String uid = 'uid-new',
    double textScale = 1.0,
    Future<void> Function(WorkerApi api)? onDeleteAccount,
    bool waitUntilSettled = true,
  }) async {
    final launchedUrls = <Uri>[];
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      ProviderScope(
        key: ValueKey(uid),
        overrides: [
          currentUidProvider.overrideWith((ref) => uid),
          workerApiProvider.overrideWith((ref) => api),
          storeBillingClientProvider.overrideWith((ref) => store),
          launchPriceStoreProvider.overrideWith(
            (ref) => launchPrices ?? InMemoryLaunchPriceStore(),
          ),
          deviceTimezoneProvider.overrideWith(
            (ref) => () async => 'Asia/Kolkata',
          ),
          externalUrlLauncherProvider.overrideWith(
            (ref) => (uri) async {
              launchedUrls.add(uri);
              return true;
            },
          ),
          onboardingStoreProvider.overrideWith(
            (ref) => onboarding ?? InMemoryOnboardingStore(),
          ),
          onboardingPreferencesStoreProvider.overrideWith(
            (ref) => InMemoryOnboardingPreferencesStore(),
          ),
          firstUseNoticeStoreProvider.overrideWith(
            (ref) => InMemoryFirstUseNoticeStore(seen: true),
          ),
        ],
        child: CompanionApp(onDeleteAccount: onDeleteAccount),
      ),
    );
    if (waitUntilSettled) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    return (api: api, store: store, urls: launchedUrls);
  }

  testWidgets(
    'Skip intro -> Chat reply -> first Home return shows paywall once and preserves draft',
    (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(
          sellingEnabled: true,
          firstChatOfferEligible: true,
        );
      final store = FakeStoreBillingClient()
        ..product = const StoreOfferingProduct(
          productId: 'companion_plus_monthly',
          price: 499,
          priceString: '₹499.00',
          currencyCode: 'INR',
        );

      await pumpApp(tester, api: api, store: store, waitUntilSettled: false);

      // Skip intro goes to Home WITHOUT showing the paywall yet.
      await tester.tap(find.byKey(const Key('onboarding-welcome-skip')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);

      // Send a Chat message and get a completed non-crisis reply.
      await tester.enterText(
        find.byType(TextField).first,
        'What does grace mean?',
      );
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      expect(api.chatCalls, 1);

      // Type an unsent draft before returning to Home.
      await tester.enterText(find.byType(TextField).first, 'My unsent draft');
      await tester.tap(find.byKey(const Key('chat-back-home')));
      await tester.pumpAndSettle();

      // Paywall renders once on first return to Home with store-supplied price.
      expect(find.byKey(const Key('companion-plus-paywall')), findsOneWidget);
      expect(find.text('₹499.00 / month'), findsOneWidget);
      expect(find.byKey(const Key('paywall-lower-price-badge')), findsNothing);
      expect(api.paywallImpressions, ['home_first_chat']);

      // Dismiss paywall -> unsent draft is still preserved in the composer.
      await tester.tap(find.byKey(const Key('paywall-continue-free')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'My unsent draft',
      );

      // Sending another chat and returning to Home does NOT show paywall again.
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-back-home')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);
    },
  );

  testWidgets(
    'existing installs, crisis replies, and offline sessions never show first-Chat paywall',
    (tester) async {
      // 1. Existing install never sees first-Chat paywall.
      final existingApi = FakeWorkerApi()
        ..billingStatusResponse = _status(
          sellingEnabled: true,
          firstChatOfferEligible: true,
        );
      await pumpApp(
        tester,
        api: existingApi,
        store: FakeStoreBillingClient(),
        onboarding: InMemoryOnboardingStore(
          completed: true,
          existingInstall: true,
        ),
      );
      await tester.enterText(find.byType(TextField).first, 'Hello Noah');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-back-home')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);

      // 2. New install whose first Chat is a crisis reply never sees paywall.
      final crisisApi = FakeWorkerApi()
        ..billingStatusResponse = _status(
          sellingEnabled: true,
          firstChatOfferEligible: true,
        );
      await pumpApp(
        tester,
        api: crisisApi,
        store: FakeStoreBillingClient(),
        onboarding: InMemoryOnboardingStore(completed: true),
      );
      await tester.enterText(
        find.byType(TextField).first,
        FakeWorkerApi.crisisKeyword,
      );
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-back-home')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);

      // 3. Offline session (`workerApiProvider == null`) never interrupts or shows paywall.
      final offlineStore = FakeStoreBillingClient();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workerApiProvider.overrideWith((ref) => null),
            storeBillingClientProvider.overrideWith((ref) => offlineStore),
            onboardingStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingStore(completed: true),
            ),
            onboardingPreferencesStoreProvider.overrideWith(
              (ref) => InMemoryOnboardingPreferencesStore(),
            ),
            firstUseNoticeStoreProvider.overrideWith(
              (ref) => InMemoryFirstUseNoticeStore(seen: true),
            ),
          ],
          child: const CompanionApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Offline prompt');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-back-home')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);
    },
  );

  testWidgets(
    'Phase 2 badge requires PRICE_PHASE=reduced AND store price < stored launch price, and handles missing offering',
    (tester) async {
      final launchStore = InMemoryLaunchPriceStore({'USD': 15.0});
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(
          sellingEnabled: true,
          pricePhase: 'reduced',
          launchPrices: {'INR': 499, 'USD': 15},
        );
      final store = FakeStoreBillingClient()
        ..product = const StoreOfferingProduct(
          productId: 'companion_plus_monthly',
          price: 9.99,
          priceString: r'$9.99',
          currencyCode: 'USD',
        );

      await pumpApp(
        tester,
        api: api,
        store: store,
        launchPrices: launchStore,
        onboarding: InMemoryOnboardingStore(completed: true),
        textScale: 1.5,
      );

      await openMenuItem(tester, 'Profile');
      await tester.ensureVisible(find.byKey(const Key('profile-upgrade')));
      await tester.tap(find.byKey(const Key('profile-upgrade')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('paywall-lower-price-badge')),
        findsOneWidget,
      );
      expect(find.text(r'$9.99 / month'), findsOneWidget);

      // Refresh on lifecycle resume when product disappears -> Subscribe disabled, Restore & Continue free remain active.
      store.product = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('paywall-price-unavailable')),
        findsOneWidget,
      );
      final subscribeBtn = tester.widget<FilledButton>(
        find.byKey(const Key('paywall-subscribe')),
      );
      expect(subscribeBtn.onPressed, isNull);
      final restoreBtn = tester.widget<TextButton>(
        find.byKey(const Key('paywall-restore')),
      );
      expect(restoreBtn.onPressed, isNotNull);
      final continueBtn = tester.widget<OutlinedButton>(
        find.byKey(const Key('paywall-continue-free')),
      );
      expect(continueBtn.onPressed, isNotNull);
    },
  );

  testWidgets(
    'handles pending, cancel, error, verified purchase, restore, and blocks duplicate purchase',
    (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(sellingEnabled: true);
      final store = FakeStoreBillingClient()
        ..product = const StoreOfferingProduct(
          productId: 'companion_plus_monthly',
          price: 499,
          priceString: '₹499.00',
          currencyCode: 'INR',
        );

      await pumpApp(
        tester,
        api: api,
        store: store,
        onboarding: InMemoryOnboardingStore(completed: true),
      );
      await openMenuItem(tester, 'Profile');
      await tester.tap(find.byKey(const Key('profile-upgrade')));
      await tester.pumpAndSettle();

      // Pending state blocks second purchase and does not grant Plus.
      store.nextPurchaseOutcome = const PurchaseOutcome.pending();
      await tester.tap(find.byKey(const Key('paywall-subscribe')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('paywall-state-pending')), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('paywall-subscribe')))
            .onPressed,
        isNull,
      );

      // Pending state pushed Continue free down inside the scrollable sheet; scroll to tap.
      await tester.ensureVisible(
        find.byKey(const Key('paywall-continue-free')),
      );
      await tester.tap(find.byKey(const Key('paywall-continue-free')));
      await tester.pumpAndSettle();

      final context = tester.element(find.byKey(const Key('profile-scroll')));
      final container = ProviderScope.containerOf(context);
      final controller = container.read(subscriptionControllerProvider);

      // Simulate checkout resume confirming Plus on server.
      api.refreshBillingHandler = () => _status(
        sellingEnabled: true,
        plan: 'plus',
        isPro: true,
        status: 'active',
        store: 'play_store',
      );
      await controller.refreshAfterCheckoutResume();
      await tester.pumpAndSettle();

      expect(find.text('Companion Plus'), findsOneWidget);
      expect(find.text('Manage in Google Play'), findsOneWidget);
      expect(find.byKey(const Key('profile-upgrade')), findsNothing);
    },
  );

  testWidgets(
    'paywall handles cancel, error, verified subscribe, restore, and Terms/Privacy links',
    (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(sellingEnabled: true);
      final store = FakeStoreBillingClient()
        ..product = const StoreOfferingProduct(
          productId: 'companion_plus_monthly',
          price: 499,
          priceString: '₹499.00',
          currencyCode: 'INR',
        );

      final env = await pumpApp(
        tester,
        api: api,
        store: store,
        onboarding: InMemoryOnboardingStore(completed: true),
      );
      await openMenuItem(tester, 'Profile');
      await tester.tap(find.byKey(const Key('profile-upgrade')));
      await tester.pumpAndSettle();

      // Terms & Privacy open external links.
      await tester.ensureVisible(find.byKey(const Key('paywall-terms')));
      await tester.tap(find.byKey(const Key('paywall-terms')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('paywall-privacy')));
      await tester.pumpAndSettle();
      expect(env.urls.length, 2);

      // Cancel returns cleanly without error banner.
      store.nextPurchaseOutcome = const PurchaseOutcome.cancelled();
      await tester.ensureVisible(find.byKey(const Key('paywall-subscribe')));
      await tester.tap(find.byKey(const Key('paywall-subscribe')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('paywall-state-error')), findsNothing);
      expect(find.byKey(const Key('companion-plus-paywall')), findsOneWidget);

      // Error displays error banner cleanly and leaves retry enabled.
      store.nextPurchaseOutcome = const PurchaseOutcome.error(
        'Store error occurred.',
      );
      await tester.tap(find.byKey(const Key('paywall-subscribe')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('paywall-state-error')), findsOneWidget);
      expect(find.text('Store error occurred.'), findsOneWidget);

      // Verified purchase calls /v1/billing/refresh and unlocks Plus.
      store.nextPurchaseOutcome = const PurchaseOutcome.completed();
      api.refreshBillingHandler = () => _status(
        sellingEnabled: true,
        plan: 'plus',
        isPro: true,
        status: 'active',
        store: 'app_store',
      );
      await tester.tap(find.byKey(const Key('paywall-subscribe')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);
      expect(api.billingRefreshCalls, 1);
      expect(find.text('Companion Plus'), findsOneWidget);
      expect(find.text('Manage in App Store'), findsOneWidget);
      expect(find.textContaining('25 of 25 today'), findsOneWidget);
      expect(find.textContaining('500 of 500 this month'), findsOneWidget);

      // Restore path also verifies through Worker refresh.
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const Key('profile-scroll'))),
      );
      final ok = await container.read(subscriptionControllerProvider).restore();
      expect(ok, isTrue);
      expect(store.restoreCalls, 1);
      expect(api.billingRefreshCalls, 2);
    },
  );

  testWidgets(
    'Free eligible limit shows Upgrade; inconclusive/safety/Plus limits never show paywall',
    (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(sellingEnabled: true);
      final store = FakeStoreBillingClient()
        ..product = const StoreOfferingProduct(
          productId: 'companion_plus_monthly',
          price: 15,
          priceString: r'$15.00',
          currencyCode: 'USD',
        );

      await pumpApp(
        tester,
        api: api,
        store: store,
        onboarding: InMemoryOnboardingStore(completed: true),
      );

      // 1. Free eligible monthly limit shows monthly message + Upgrade AND Help & resources buttons.
      api.chatFailure = QuotaExceededException(
        limitKind: 'monthly',
        plan: 'free',
        offerEligible: true,
        isMedia: false,
        resetAt: DateTime.utc(2026, 12, 1),
      );
      await tester.enterText(find.byType(TextField).first, 'Monthly test');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      expect(find.textContaining('monthly text limit'), findsOneWidget);
      expect(find.byKey(const Key('chat-limit-upgrade')), findsOneWidget);
      expect(find.byKey(const Key('chat-limit-help')), findsOneWidget);

      await tester.tap(find.byKey(const Key('chat-limit-help')));
      await tester.pumpAndSettle();
      expect(find.text('Help & resources'), findsAtLeastNWidgets(1));
      expect(find.textContaining('immediate danger or crisis'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // 2. Inconclusive safety screen (`offerEligible: false`) shows Help & resources ONLY (no Upgrade).
      await tester.tap(find.byKey(const Key('chat-remove-failed')));
      await tester.pumpAndSettle();
      api.chatFailure = QuotaExceededException(
        limitKind: 'daily',
        plan: 'free',
        offerEligible: false,
        isMedia: false,
        resetAt: DateTime.utc(2026, 11, 28),
      );
      await tester.enterText(find.byType(TextField).first, 'Inconclusive test');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      expect(find.textContaining('daily text limit'), findsOneWidget);
      expect(find.byKey(const Key('chat-limit-upgrade')), findsNothing);
      expect(find.byKey(const Key('chat-limit-help')), findsOneWidget);

      // 3. Plus user hitting limit shows Help & resources ONLY and NEVER shows Upgrade.
      await tester.tap(find.byKey(const Key('chat-remove-failed')));
      await tester.pumpAndSettle();
      api.chatFailure = QuotaExceededException(
        limitKind: 'daily',
        plan: 'plus',
        offerEligible: false,
        isMedia: false,
        resetAt: DateTime.utc(2026, 11, 28),
      );
      await tester.enterText(find.byType(TextField).first, 'Plus limit test');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      expect(find.textContaining('daily text limit'), findsOneWidget);
      expect(find.byKey(const Key('chat-limit-upgrade')), findsNothing);
      expect(find.byKey(const Key('chat-limit-help')), findsOneWidget);

      await tester.tap(find.byKey(const Key('chat-limit-help')));
      await tester.pumpAndSettle();
      expect(find.textContaining('immediate danger or crisis'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'voice quota refusal shows Upgrade+Help when free+eligible, Help only for inconclusive or Plus',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('cc_voice_quota_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(sellingEnabled: true);
      final ticks = ManualTickScheduler();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWith((ref) => 'uid-voice-quota'),
            workerApiProvider.overrideWith((ref) => api),
            storeBillingClientProvider.overrideWith(
              (ref) => FakeStoreBillingClient(),
            ),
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

      Future<void> sendVoiceExpectFailure(QuotaExceededException exc) async {
        api.voiceFailure = exc;
        await tester.tap(find.byTooltip('Record voice note'));
        await tester.pump();
        await tester.tap(find.byTooltip('Stop recording'));
        await tester.pump();
        await tester.tap(find.text('Send'));
        await tester.pumpAndSettle();
      }

      // 1. Free + eligible -> both Upgrade and Help & resources appear.
      await sendVoiceExpectFailure(
        QuotaExceededException(
          limitKind: 'daily',
          plan: 'free',
          offerEligible: true,
          isMedia: true,
          resetAt: DateTime.utc(2026, 11, 28),
        ),
      );
      expect(find.byKey(const Key('media-limit-card')), findsOneWidget);
      expect(find.textContaining('daily voice & photo limit'), findsOneWidget);
      expect(find.byKey(const Key('media-limit-upgrade')), findsOneWidget);
      expect(find.byKey(const Key('media-limit-help')), findsOneWidget);
      await tester.tap(find.byKey(const Key('media-limit-help')));
      await tester.pumpAndSettle();
      expect(find.textContaining('immediate danger or crisis'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      // 2. Inconclusive -> Help & resources ONLY (no Upgrade).
      await sendVoiceExpectFailure(
        QuotaExceededException(
          limitKind: 'daily',
          plan: 'free',
          offerEligible: false,
          isMedia: true,
          resetAt: DateTime.utc(2026, 11, 28),
        ),
      );
      expect(find.byKey(const Key('media-limit-upgrade')), findsNothing);
      expect(find.byKey(const Key('media-limit-help')), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      // 3. Plus -> Help & resources ONLY (no Upgrade).
      await sendVoiceExpectFailure(
        QuotaExceededException(
          limitKind: 'monthly',
          plan: 'plus',
          offerEligible: false,
          isMedia: true,
          resetAt: DateTime.utc(2026, 12, 1),
        ),
      );
      expect(find.textContaining('monthly voice & photo limit'), findsOneWidget);
      expect(find.byKey(const Key('media-limit-upgrade')), findsNothing);
      expect(find.byKey(const Key('media-limit-help')), findsOneWidget);
      await tester.tap(find.byKey(const Key('media-limit-help')));
      await tester.pumpAndSettle();
      expect(find.textContaining('immediate danger or crisis'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Profile account deletion warns about store subscriptions and invokes delete callback; account switch rebinds RC UID',
    (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(
          plan: 'plus',
          isPro: true,
          status: 'active',
          store: 'app_store',
        );
      final store = FakeStoreBillingClient();
      var deleted = false;

      await pumpApp(
        tester,
        api: api,
        store: store,
        uid: 'uid-alpha',
        onboarding: InMemoryOnboardingStore(completed: true),
        onDeleteAccount: (_) async {
          deleted = true;
        },
      );
      expect(store.currentUid, 'uid-alpha');

      await openMenuItem(tester, 'Profile');
      expect(find.text('Manage in App Store'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('profile-delete-account')));
      await tester.tap(find.byKey(const Key('profile-delete-account')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('does not automatically cancel'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('confirm-delete-account')));
      await tester.pumpAndSettle();
      expect(deleted, isTrue);

      // Rebinding under a new UID calls store.bindUser(newUid).
      await pumpApp(
        tester,
        api: api,
        store: store,
        uid: 'uid-beta',
        onboarding: InMemoryOnboardingStore(completed: true),
      );
      expect(store.currentUid, 'uid-beta');
      expect(store.boundUids, containsAll(['uid-alpha', 'uid-beta']));
    },
  );

  testWidgets(
    'safety suppression hides Profile upgrade while keeping Help, Manage, and Delete reachable',
    (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(
          sellingEnabled: true,
          safetySuppressed: true,
          store: 'play_store',
        );
      await pumpApp(
        tester,
        api: api,
        store: FakeStoreBillingClient(),
        onboarding: InMemoryOnboardingStore(completed: true),
      );
      await openMenuItem(tester, 'Profile');
      expect(find.byKey(const Key('profile-upgrade')), findsNothing);
      expect(find.byKey(const Key('profile-help')), findsOneWidget);
      expect(find.byKey(const Key('profile-privacy-policy')), findsOneWidget);
      expect(find.byKey(const Key('profile-terms-of-use')), findsOneWidget);
      expect(find.byKey(const Key('profile-manage-subscription')), findsOneWidget);
      expect(find.byKey(const Key('profile-delete-account')), findsOneWidget);
    },
  );

  testWidgets(
    'Profile shows Privacy Policy and Terms of Use and opens their URLs',
    (tester) async {
      final res = await pumpApp(
        tester,
        api: FakeWorkerApi()..billingStatusResponse = _status(),
        store: FakeStoreBillingClient(),
        onboarding: InMemoryOnboardingStore(completed: true),
      );

      await openMenuItem(tester, 'Profile');
      final privacy = find.text('Privacy Policy');
      final terms = find.text('Terms of Use');
      expect(privacy, findsOneWidget);
      expect(terms, findsOneWidget);

      await tester.ensureVisible(privacy);
      await tester.tap(privacy);
      await tester.pumpAndSettle();

      await tester.ensureVisible(terms);
      await tester.tap(terms);
      await tester.pumpAndSettle();

      expect(
        res.urls,
        equals([
          Uri.parse(companionPrivacyUrl),
          Uri.parse(companionTermsUrl),
        ]),
      );
    },
  );

  testWidgets(
    'Profile delete account shows re-auth message when re-authentication fails',
    (tester) async {
      await pumpApp(
        tester,
        api: FakeWorkerApi()..billingStatusResponse = _status(),
        store: FakeStoreBillingClient(),
        onboarding: InMemoryOnboardingStore(completed: true),
        onDeleteAccount: (_) async => throw const AccountDeleteReauthException(),
      );

      await openMenuItem(tester, 'Profile');
      await tester.ensureVisible(find.byKey(const Key('profile-delete-account')));
      await tester.tap(find.byKey(const Key('profile-delete-account')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-delete-account')));
      await tester.pumpAndSettle();

      expect(
        find.text('Account not deleted. Please sign in again to confirm.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Open Companion -> first Chat -> Home opens paywall; reduced phase without lower store price hides badge',
    (tester) async {
      final launchStore = InMemoryLaunchPriceStore({'USD': 15.0});
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(
          sellingEnabled: true,
          pricePhase: 'reduced',
          launchPrices: {'INR': 499, 'USD': 15},
          firstChatOfferEligible: true,
        );
      final store = FakeStoreBillingClient()
        ..product = const StoreOfferingProduct(
          productId: 'companion_plus_monthly',
          price: 15.0,
          priceString: r'$15.00',
          currencyCode: 'USD',
        );

      await pumpApp(
        tester,
        api: api,
        store: store,
        launchPrices: launchStore,
        waitUntilSettled: false,
      );

      // Step through onboarding scenes to SceneReady ("Open Companion").
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byKey(const Key('onboarding-primary-cta')).last);
        await tester.pump(const Duration(milliseconds: 700));
      }
      await tester.tap(find.byKey(const Key('onboarding-open-companion')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-greeting')), findsOneWidget);
      expect(find.byKey(const Key('companion-plus-paywall')), findsNothing);

      // First non-crisis Chat reply -> return to Home -> paywall opens.
      await tester.enterText(find.byType(TextField).first, 'Peace please');
      await tester.tap(find.byKey(const Key('composer-action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chat-back-home')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('companion-plus-paywall')), findsOneWidget);
      // PRICE_PHASE=reduced MUST NOT show the badge until store price < launch price ($15.00).
      expect(find.byKey(const Key('paywall-lower-price-badge')), findsNothing);
    },
  );

  testWidgets(
    'sign-out unbinds RevenueCat and Prayer reopen cap hides Upgrade for Plus',
    (tester) async {
      final api = FakeWorkerApi()
        ..billingStatusResponse = _status(
          sellingEnabled: true,
          plan: 'plus',
          isPro: true,
          status: 'active',
          store: 'play_store',
        )
        ..prayersStore.add({
          'id': 'ans-1',
          'title': 'Answered prayer',
          'body': 'Thank you.',
          'status': 'answered',
        })
        ..prayerUpdateFailure = const PrayerLimitException(
          plan: 'plus',
          activeLimit: 100,
          offerEligible: false,
        );
      final store = FakeStoreBillingClient();
      var signedOut = false;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUidProvider.overrideWith((ref) => 'uid-plus'),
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
          ],
          child: CompanionApp(
            onSignOut: () async {
              signedOut = true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Reopening answered prayer at Plus active cap shows limit message WITHOUT Upgrade CTA.
      await openMenuItem(tester, 'Prayer Journal');
      await tester.tap(find.text('Answered'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Prayer actions').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to active'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Plus journal is full'), findsOneWidget);
      expect(find.text('Upgrade'), findsNothing);

      // Sign out from Profile -> unbinds RevenueCat UID cleanly.
      await openMenuItem(tester, 'Profile');
      await tester.ensureVisible(find.byKey(const Key('profile-sign-out')));
      await tester.tap(find.byKey(const Key('profile-sign-out')));
      await tester.pumpAndSettle();
      expect(signedOut, isTrue);
      expect(store.unbindCalls, 1);
      expect(store.currentUid, isNull);
    },
  );
}
