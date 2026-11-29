import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;

import 'package:flutter/foundation.dart' show ChangeNotifier, kIsWeb;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'onboarding.dart';
import 'worker_api.dart';

const companionPlusEntitlementId = 'companion_plus';

const _rcIosApiKey = String.fromEnvironment('REVENUECAT_IOS_API_KEY');
const _rcAndroidApiKey = String.fromEnvironment('REVENUECAT_ANDROID_API_KEY');

const companionTermsUrl = String.fromEnvironment(
  'TERMS_URL',
  defaultValue: 'https://christian-companion-api.habitpause.workers.dev/terms',
);
const companionPrivacyUrl = String.fromEnvironment(
  'PRIVACY_URL',
  defaultValue:
      'https://christian-companion-api.habitpause.workers.dev/privacy',
);
const companionAccountDeletionUrl = String.fromEnvironment(
  'ACCOUNT_DELETION_URL',
  defaultValue:
      'https://christian-companion-api.habitpause.workers.dev/account-deletion',
);

const appleManageSubscriptionsUrl =
    'https://apps.apple.com/account/subscriptions';
const playManageSubscriptionsUrl =
    'https://play.google.com/store/account/subscriptions';

const _timezoneChannel = MethodChannel('christian_companion/timezone');

Future<String?> readDeviceIanaTimeZone() async {
  if (kIsWeb) return null;
  try {
    final name = await _timezoneChannel.invokeMethod<String>('getTimeZoneName');
    final trimmed = name?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  } catch (_) {
    return null;
  }
}

final deviceTimezoneProvider = Provider<Future<String?> Function()>(
  (ref) => readDeviceIanaTimeZone,
  dependencies: const [],
);

final externalUrlLauncherProvider = Provider<Future<bool> Function(Uri)>(
  (ref) =>
      (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
  dependencies: const [],
);

class StoreOfferingProduct {
  const StoreOfferingProduct({
    required this.productId,
    required this.price,
    required this.priceString,
    required this.currencyCode,
    this.subscriptionPeriod = 'P1M',
    this.packageIdentifier = r'$rc_monthly',
    this.rawPackage,
  });

  final String productId;
  final double price;
  final String priceString;
  final String currencyCode;
  final String? subscriptionPeriod;
  final String packageIdentifier;
  final Package? rawPackage;

  String get periodLabel {
    return switch (subscriptionPeriod) {
      'P1M' || null => 'month',
      'P1W' => 'week',
      'P1Y' => 'year',
      _ => 'month',
    };
  }
}

enum PurchaseOutcomeKind {
  completed,
  cancelled,
  pending,
  alreadyInProgress,
  error,
}

class PurchaseOutcome {
  const PurchaseOutcome._(this.kind, {this.message, this.managementUrl});

  const PurchaseOutcome.completed({String? managementUrl})
    : this._(PurchaseOutcomeKind.completed, managementUrl: managementUrl);
  const PurchaseOutcome.cancelled() : this._(PurchaseOutcomeKind.cancelled);
  const PurchaseOutcome.pending([String? message])
    : this._(PurchaseOutcomeKind.pending, message: message);
  const PurchaseOutcome.alreadyInProgress()
    : this._(PurchaseOutcomeKind.alreadyInProgress);
  const PurchaseOutcome.error(String message)
    : this._(PurchaseOutcomeKind.error, message: message);

  final PurchaseOutcomeKind kind;
  final String? message;
  final String? managementUrl;
}

abstract class StoreBillingClient {
  Future<void> bindUser(String uid);
  Future<void> unbindUser();
  Future<StoreOfferingProduct?> fetchMonthlyProduct();
  Future<List<StoreOfferingProduct>> fetchCreditPacks();
  Future<PurchaseOutcome> purchase(StoreOfferingProduct product);
  Future<PurchaseOutcome> restore();
  Future<String?> managementUrl();
}

class RevenueCatBillingClient implements StoreBillingClient {
  static bool _configured = false;
  static String? _boundUid;

  String? get _platformApiKey {
    if (kIsWeb) return null;
    if (Platform.isIOS) return _rcIosApiKey.isEmpty ? null : _rcIosApiKey;
    if (Platform.isAndroid) {
      return _rcAndroidApiKey.isEmpty ? null : _rcAndroidApiKey;
    }
    return null;
  }

  Future<bool> _ensureConfigured({String? uid}) async {
    final key = _platformApiKey;
    if (key == null) return false;
    if (!_configured) {
      final config = PurchasesConfiguration(key)..appUserID = uid;
      await Purchases.configure(config);
      _configured = true;
      _boundUid = uid;
    }
    return true;
  }

  @override
  Future<void> bindUser(String uid) async {
    if (!await _ensureConfigured(uid: uid)) return;
    if (_boundUid == uid) return;
    await Purchases.logIn(uid);
    _boundUid = uid;
  }

  @override
  Future<void> unbindUser() async {
    if (!_configured) return;
    try {
      final anon = await Purchases.isAnonymous;
      if (!anon) await Purchases.logOut();
    } catch (_) {
      // Safe to ignore during sign-out cleanup.
    } finally {
      _boundUid = null;
    }
  }

  StoreOfferingProduct? _productFromPackage(Package pkg) {
    final storeProduct = pkg.storeProduct;
    if (storeProduct.priceString.trim().isEmpty || storeProduct.price <= 0) {
      return null;
    }
    return StoreOfferingProduct(
      productId: storeProduct.identifier,
      price: storeProduct.price,
      priceString: storeProduct.priceString,
      currencyCode: storeProduct.currencyCode.toUpperCase(),
      subscriptionPeriod: storeProduct.subscriptionPeriod,
      packageIdentifier: pkg.identifier,
      rawPackage: pkg,
    );
  }

  @override
  Future<StoreOfferingProduct?> fetchMonthlyProduct() async {
    if (!await _ensureConfigured()) return null;
    try {
      final offerings = await Purchases.getOfferings();
      final current = offerings.current;
      if (current == null) return null;
      Package? pkg = current.monthly;
      pkg ??= current.availablePackages
          .where((p) => p.packageType == PackageType.monthly)
          .firstOrNull;
      if (pkg == null) return null;
      return _productFromPackage(pkg);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<StoreOfferingProduct>> fetchCreditPacks() async {
    if (!await _ensureConfigured()) return const [];
    try {
      final offerings = await Purchases.getOfferings();
      final packsOffering = offerings.all['credit_packs'];
      if (packsOffering == null) return const [];
      final packs = <StoreOfferingProduct>[];
      for (final id in const ['small', 'large']) {
        final pkg = packsOffering.availablePackages
            .where((p) => p.identifier == id)
            .firstOrNull;
        if (pkg == null) continue;
        final product = _productFromPackage(pkg);
        if (product != null) packs.add(product);
      }
      return List<StoreOfferingProduct>.unmodifiable(packs);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<PurchaseOutcome> purchase(StoreOfferingProduct product) async {
    if (!await _ensureConfigured()) {
      return const PurchaseOutcome.error(
        'Store purchases are not configured in this build.',
      );
    }
    final pkg = product.rawPackage;
    if (pkg == null) {
      return const PurchaseOutcome.error(
        'Subscription product is currently unavailable.',
      );
    }
    try {
      final result = await Purchases.purchase(PurchaseParams.package(pkg));
      return PurchaseOutcome.completed(
        managementUrl: result.customerInfo.managementURL,
      );
    } on PlatformException catch (error) {
      final code = PurchasesErrorHelper.getErrorCode(error);
      return switch (code) {
        PurchasesErrorCode.purchaseCancelledError =>
          const PurchaseOutcome.cancelled(),
        PurchasesErrorCode.paymentPendingError => const PurchaseOutcome.pending(
          'Your purchase is pending store confirmation. Companion Plus activates once payment settles.',
        ),
        PurchasesErrorCode.operationAlreadyInProgressError =>
          const PurchaseOutcome.alreadyInProgress(),
        PurchasesErrorCode.offlineConnectionError ||
        PurchasesErrorCode.networkError => const PurchaseOutcome.error(
          'No network connection. Check your internet and try again.',
        ),
        _ => const PurchaseOutcome.error(
          'Could not complete purchase. Please try again.',
        ),
      };
    } catch (_) {
      return const PurchaseOutcome.error(
        'Could not complete purchase. Please try again.',
      );
    }
  }

  @override
  Future<PurchaseOutcome> restore() async {
    if (!await _ensureConfigured()) {
      return const PurchaseOutcome.error(
        'Store restore is not configured in this build.',
      );
    }
    try {
      final info = await Purchases.restorePurchases();
      return PurchaseOutcome.completed(managementUrl: info.managementURL);
    } on PlatformException catch (error) {
      final code = PurchasesErrorHelper.getErrorCode(error);
      if (code == PurchasesErrorCode.offlineConnectionError ||
          code == PurchasesErrorCode.networkError) {
        return const PurchaseOutcome.error(
          'Could not reach the store. Check your internet and try again.',
        );
      }
      return const PurchaseOutcome.error(
        'Could not restore purchases. Please try again.',
      );
    } catch (_) {
      return const PurchaseOutcome.error(
        'Could not restore purchases. Please try again.',
      );
    }
  }

  @override
  Future<String?> managementUrl() async {
    if (!_configured) return null;
    try {
      final info = await Purchases.getCustomerInfo();
      return info.managementURL;
    } catch (_) {
      return null;
    }
  }
}

/// Persists observed Phase 1 ("launch") store prices per currency so Phase 2
/// badge rendering strictly checks `PRICE_PHASE == "reduced"` AND
/// `currentPrice < storedLaunchPrice`.
abstract class LaunchPriceStore {
  Future<double?> load(String currencyCode);
  Future<void> saveIfAbsent(String currencyCode, double price);
}

class FileLaunchPriceStore implements LaunchPriceStore {
  FileLaunchPriceStore({this.fileName = 'companion_plus_launch_prices.json'});

  final String fileName;
  Map<String, double>? _memory;

  Future<File?> _file() async {
    try {
      final dir = await getApplicationSupportDirectory().timeout(
        const Duration(seconds: 2),
      );
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return File('${dir.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, double>> _readAll() async {
    if (_memory != null) return _memory!;
    final file = await _file();
    if (file == null || !file.existsSync()) return _memory = {};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return _memory = {};
      return _memory = {
        for (final entry in decoded.entries)
          if (entry.value is num)
            '${entry.key}'.toUpperCase(): (entry.value as num).toDouble(),
      };
    } catch (_) {
      return _memory = {};
    }
  }

  @override
  Future<double?> load(String currencyCode) async {
    final map = await _readAll();
    return map[currencyCode.toUpperCase()];
  }

  @override
  Future<void> saveIfAbsent(String currencyCode, double price) async {
    final key = currencyCode.toUpperCase();
    final map = await _readAll();
    if (map.containsKey(key)) return;
    map[key] = price;
    _memory = map;
    final file = await _file();
    if (file == null) return;
    try {
      file.writeAsStringSync(jsonEncode(map));
    } catch (_) {}
  }
}

class InMemoryLaunchPriceStore implements LaunchPriceStore {
  InMemoryLaunchPriceStore([Map<String, double>? initial])
    : _prices = {...?initial};

  final Map<String, double> _prices;

  @override
  Future<double?> load(String currencyCode) async =>
      _prices[currencyCode.toUpperCase()];

  @override
  Future<void> saveIfAbsent(String currencyCode, double price) async {
    final key = currencyCode.toUpperCase();
    _prices.putIfAbsent(key, () => price);
  }
}

enum PurchaseUiState {
  idle,
  purchasing,
  pending,
  awaitingVerification,
  restoring,
  error,
}

class SubscriptionController extends ChangeNotifier {
  SubscriptionController({
    required this.api,
    required this.uid,
    required this.storeClient,
    required this.launchPriceStore,
    required this.onboardingStore,
    required this.readTimezone,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final WorkerApi? api;
  final String? uid;
  final StoreBillingClient storeClient;
  final LaunchPriceStore launchPriceStore;
  final OnboardingStore onboardingStore;
  final Future<String?> Function() readTimezone;
  final DateTime Function() _now;

  BillingStatus? _status;
  StoreOfferingProduct? _product;
  List<StoreOfferingProduct> _creditPacks = const [];
  double? _cachedLaunchPrice;
  bool _loadingProduct = false;
  bool _loadingCreditPacks = false;
  bool _loadingStatus = false;
  PurchaseUiState _uiState = PurchaseUiState.idle;
  String? _message;
  String? _managementUrl;
  bool _armedFirstChatOffer = false;
  bool _shownFirstChatOffer = false;
  bool _pendingCreditSyncRetry = false;
  bool _lowBalanceHintShown = false;
  bool _disposed = false;
  Timer? _resetTimer;
  DateTime? _lastResumeRefresh;

  BillingStatus? get status => _status;
  StoreOfferingProduct? get product => _product;
  List<StoreOfferingProduct> get creditPacks => _creditPacks;
  bool get loadingProduct => _loadingProduct;
  bool get loadingCreditPacks => _loadingCreditPacks;
  bool get loadingStatus => _loadingStatus;
  PurchaseUiState get uiState => _uiState;
  String? get message => _message;
  bool get isPlus => _status?.isPro == true;
  bool get lowBalanceHintShown => _lowBalanceHintShown;
  void markLowBalanceHintShown() {
    _lowBalanceHintShown = true;
  }

  bool get isBusy =>
      _uiState == PurchaseUiState.purchasing ||
      _uiState == PurchaseUiState.pending ||
      _uiState == PurchaseUiState.awaitingVerification ||
      _uiState == PurchaseUiState.restoring;

  /// Shows "New lower monthly price" strictly when the server config sets
  /// `PRICE_PHASE=reduced` AND the store-supplied price is lower than the
  /// stored launch price for that currency.
  bool get showNewLowerMonthlyPrice {
    final st = _status;
    final prod = _product;
    if (st == null || prod == null || st.pricePhase != 'reduced') return false;
    final baseline =
        _cachedLaunchPrice ?? st.launchPrices[prod.currencyCode.toUpperCase()];
    if (baseline == null) return false;
    return prod.price < baseline;
  }

  String? manageSubscriptionUrl() {
    if (_status?.store == 'app_store') return appleManageSubscriptionsUrl;
    if (_status?.store == 'play_store') return playManageSubscriptionsUrl;
    if (_managementUrl != null && _managementUrl!.isNotEmpty) {
      return _managementUrl;
    }
    if (!kIsWeb && Platform.isIOS) return appleManageSubscriptionsUrl;
    if (!kIsWeb && Platform.isAndroid) return playManageSubscriptionsUrl;
    return null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  String? get _detectedStorefront {
    final code = _product?.currencyCode.toUpperCase();
    if (code == 'INR') return 'IN';
    if (code == 'USD') return 'US';
    return null;
  }

  Future<void> initialize() async {
    final worker = api;
    final currentUid = uid;
    if (worker == null || currentUid == null) return;
    try {
      await storeClient.bindUser(currentUid);
    } catch (_) {}
    await Future.wait([refreshStatus(), refreshProduct()]);
    if (_status?.creditsEnabled == true && _creditPacks.isEmpty) {
      await loadCreditPacks();
    }
    if (_detectedStorefront != null &&
        _status != null &&
        _status!.storefront != _detectedStorefront) {
      unawaited(refreshStatus());
    }
    unawaited(_syncTimezoneIfNeeded());
  }

  Future<void> _syncTimezoneIfNeeded() async {
    final worker = api;
    final st = _status;
    if (worker == null || st == null) return;
    final deviceTz = await readTimezone();
    if (deviceTz == null || deviceTz == st.timezone) return;
    try {
      final profile = await worker.profile();
      await worker.saveProfile({...profile, 'timezone': deviceTz});
      await refreshStatus();
    } catch (_) {
      // Rate-limited (24h) or offline; retried on future launch.
    }
  }

  Future<void> refreshStatus() async {
    final worker = api;
    if (worker == null) return;
    _loadingStatus = true;
    _notify();
    try {
      _status = await worker.billingStatus(storefront: _detectedStorefront);
      await _recordLaunchPriceIfPhaseLaunch();
      await _retryPendingCreditSyncIfNeeded();
      if (_status?.creditsEnabled == true &&
          _creditPacks.isEmpty &&
          !_loadingCreditPacks) {
        unawaited(loadCreditPacks());
      }
    } catch (_) {
      // Keep prior status if offline or transient error.
    } finally {
      _scheduleResetRefresh(_status?.usage?.credits);
      _loadingStatus = false;
      _notify();
    }
  }

  Future<void> loadCreditPacks() async {
    if (api == null) return;
    _loadingCreditPacks = true;
    _notify();
    try {
      if (uid != null) await storeClient.bindUser(uid!);
      _creditPacks = await storeClient.fetchCreditPacks();
    } catch (_) {
      _creditPacks = const [];
    } finally {
      _loadingCreditPacks = false;
      _notify();
    }
  }

  Future<void> _retryPendingCreditSyncIfNeeded() async {
    final worker = api;
    if (!_pendingCreditSyncRetry || worker == null) return;
    _pendingCreditSyncRetry = false;
    try {
      final result = await worker.syncCredits();
      final usage = result['usage'];
      if (usage is Map<String, dynamic>) {
        updateUsageFromReply(usage);
      }
    } catch (_) {
      // Retry sync once on the next refresh only.
    }
  }

  Future<void> refreshProduct() async {
    if (api == null) return;
    _loadingProduct = true;
    _notify();
    try {
      if (uid != null) await storeClient.bindUser(uid!);
      _product = await storeClient.fetchMonthlyProduct();
      _managementUrl = await storeClient.managementUrl();
      await _recordLaunchPriceIfPhaseLaunch();
    } catch (_) {
      _product = null;
    } finally {
      _loadingProduct = false;
      _notify();
    }
  }

  Future<void> _recordLaunchPriceIfPhaseLaunch() async {
    final prod = _product;
    final st = _status;
    if (prod == null || st == null) return;
    if (st.pricePhase == 'launch') {
      await launchPriceStore.saveIfAbsent(prod.currencyCode, prod.price);
    }
    _cachedLaunchPrice = await launchPriceStore.load(prod.currencyCode);
  }

  Future<void> refreshOnPaywallOpen() async {
    _message = null;
    if (_uiState == PurchaseUiState.error) _uiState = PurchaseUiState.idle;
    await refreshProduct();
    await refreshStatus();
  }

  Future<void> refreshAfterCheckoutResume() async {
    await refreshProduct();
    if (_uiState == PurchaseUiState.pending) {
      await verifyWithServer();
    } else {
      await refreshStatus();
    }
  }

  void updateUsageFromReply(Object? usageJson) {
    final st = _status;
    if (st == null || usageJson is! Map<String, dynamic>) return;
    updateUsageSnapshot(UsageSnapshot.fromJson(usageJson));
  }

  /// Applies a pre-parsed [UsageSnapshot] to the current status.
  ///
  /// Shared by [updateUsageFromReply] (from JSON) and direct
  /// [QuotaExceededException.usage] propagation so out-of-credits errors
  /// update the balance immediately without re-serializing.
  void updateUsageSnapshot(UsageSnapshot snap) {
    final st = _status;
    if (st == null) return;
    _status = st.copyWith(
      plan: snap.plan,
      isPro: snap.isPro,
      usage: snap,
    );
    _scheduleResetRefresh(snap.credits);
    _notify();
  }

  void noteChatCompleted({required bool crisis}) {
    if (crisis) {
      _armedFirstChatOffer = false;
      unawaited(refreshStatus());
      return;
    }
    if (api != null && !onboardingStore.isExistingInstall && !isPlus) {
      _armedFirstChatOffer = true;
    }
  }

  bool get shouldShowFirstChatOfferOnHomeReturn {
    if (api == null || !_armedFirstChatOffer || _shownFirstChatOffer) {
      return false;
    }
    if (onboardingStore.isExistingInstall) return false;
    final st = _status;
    if (st == null) return false;
    return st.sellingEnabled &&
        !st.isPro &&
        !st.safetySuppressed &&
        st.firstChatOfferEligible;
  }

  Future<void> markPaywallRendered(String source) async {
    if (source == 'home_first_chat') {
      _armedFirstChatOffer = false;
      _shownFirstChatOffer = true;
    }
    final worker = api;
    if (worker == null) return;
    try {
      await worker.recordPaywallImpression(source: source);
      if (source == 'home_first_chat' && _status != null) {
        _status = _status!.copyWith(
          paywallSeen: true,
          firstChatOfferEligible: false,
        );
        _notify();
      }
    } catch (_) {}
  }

  Future<bool> subscribe() async {
    if (isBusy) return false;
    final prod = _product;
    final worker = api;
    if (prod == null || worker == null) return false;

    _uiState = PurchaseUiState.purchasing;
    _message = null;
    _notify();

    try {
      if (uid != null) await storeClient.bindUser(uid!);
    } catch (_) {}

    final outcome = await storeClient.purchase(prod);
    if (outcome.managementUrl != null) _managementUrl = outcome.managementUrl;

    switch (outcome.kind) {
      case PurchaseOutcomeKind.cancelled:
        _uiState = PurchaseUiState.idle;
        _message = null;
        _notify();
        return false;
      case PurchaseOutcomeKind.pending:
        _uiState = PurchaseUiState.pending;
        _message =
            outcome.message ??
            'Payment is pending confirmation. Companion Plus activates once settled.';
        _notify();
        return false;
      case PurchaseOutcomeKind.alreadyInProgress:
        _uiState = PurchaseUiState.pending;
        _message = 'A purchase is already in progress.';
        _notify();
        return false;
      case PurchaseOutcomeKind.error:
        _uiState = PurchaseUiState.error;
        _message =
            outcome.message ?? 'Could not complete purchase. Please try again.';
        _notify();
        return false;
      case PurchaseOutcomeKind.completed:
        return verifyWithServer();
    }
  }

  Future<bool> restore() async {
    if (isBusy || api == null) return false;
    if (uid != null) await storeClient.bindUser(uid!);

    _uiState = PurchaseUiState.restoring;
    _message = null;
    _notify();

    final outcome = await storeClient.restore();
    if (outcome.managementUrl != null) _managementUrl = outcome.managementUrl;

    if (outcome.kind == PurchaseOutcomeKind.error) {
      _uiState = PurchaseUiState.error;
      _message =
          outcome.message ?? 'Could not restore purchases. Please try again.';
      _notify();
      return false;
    }

    final ok = await verifyWithServer();
    if (!ok && _uiState == PurchaseUiState.idle) {
      _message = 'No active Companion Plus subscription was found.';
      _notify();
    }
    return ok;
  }

  Future<bool> buyCreditPack(StoreOfferingProduct product) async {
    if (isBusy) return false;
    final worker = api;
    if (worker == null) return false;

    _uiState = PurchaseUiState.purchasing;
    _message = null;
    _notify();

    try {
      if (uid != null) await storeClient.bindUser(uid!);
    } catch (_) {}

    final outcome = await storeClient.purchase(product);
    if (outcome.managementUrl != null) _managementUrl = outcome.managementUrl;

    switch (outcome.kind) {
      case PurchaseOutcomeKind.cancelled:
        _uiState = PurchaseUiState.idle;
        _message = null;
        _notify();
        return false;
      case PurchaseOutcomeKind.pending:
        _uiState = PurchaseUiState.pending;
        _message =
            outcome.message ??
            'Your purchase is pending store confirmation. Your credits will appear once settled.';
        _notify();
        return false;
      case PurchaseOutcomeKind.alreadyInProgress:
        _uiState = PurchaseUiState.pending;
        _message = 'A purchase is already in progress.';
        _notify();
        return false;
      case PurchaseOutcomeKind.error:
        _uiState = PurchaseUiState.error;
        _message =
            outcome.message ?? 'Could not complete purchase. Please try again.';
        _notify();
        return false;
      case PurchaseOutcomeKind.completed:
        _uiState = PurchaseUiState.awaitingVerification;
        _message = 'Adding your credits…';
        _notify();
        try {
          final result = await worker.syncCredits();
          final usage = result['usage'];
          if (usage is! Map<String, dynamic>) {
            throw const FormatException('Missing usage in credit sync.');
          }
          updateUsageFromReply(usage);
          _pendingCreditSyncRetry = false;
          _uiState = PurchaseUiState.idle;
          _message = null;
          _notify();
          return true;
        } catch (_) {
          _pendingCreditSyncRetry = true;
          _uiState = PurchaseUiState.idle;
          _message = 'Purchase received. Your credits will appear shortly.';
          _notify();
          return false;
        }
    }
  }

  Future<void> prepareForSignOut() async {
    _status = null;
    _product = null;
    _creditPacks = const [];
    _loadingCreditPacks = false;
    _managementUrl = null;
    _armedFirstChatOffer = false;
    _shownFirstChatOffer = false;
    _pendingCreditSyncRetry = false;
    _lowBalanceHintShown = false;
    _resetTimer?.cancel();
    _resetTimer = null;
    _lastResumeRefresh = null;
    _uiState = PurchaseUiState.idle;
    _message = null;
    try {
      await storeClient.unbindUser();
    } catch (_) {}
    _notify();
  }

  Future<bool> verifyWithServer() async {
    final worker = api;
    if (worker == null) return false;
    _uiState = PurchaseUiState.awaitingVerification;
    _message = 'Confirming your subscription…';
    _notify();
    try {
      final refreshed = await worker.refreshBilling(
        storefront: _detectedStorefront ?? _status?.storefront,
        currencyCode: _product?.currencyCode,
      );
      _status = refreshed;
      _scheduleResetRefresh(_status?.usage?.credits);
      await _retryPendingCreditSyncIfNeeded();
      if (refreshed.isPro) {
        _uiState = PurchaseUiState.idle;
        _message = null;
        _notify();
        return true;
      }
      _uiState = PurchaseUiState.idle;
      _message = refreshed.verificationDegraded
          ? 'Verification service is temporarily busy. Try refreshing shortly.'
          : null;
      _notify();
      return false;
    } catch (err) {
      _uiState = PurchaseUiState.error;
      _message = requestError(err);
      _notify();
      return false;
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    _disposed = true;
    super.dispose();
  }

  /// Called when the app returns to [AppLifecycleState.resumed].
  ///
  /// Refreshes billing status at most once every 60 seconds and only
  /// when signed in. No UI or paywall is shown.
  void handleAppResumed() {
    if (_disposed || api == null || uid == null || _loadingStatus) return;
    final now = _now();
    if (_lastResumeRefresh != null &&
        now.difference(_lastResumeRefresh!) < const Duration(seconds: 60)) {
      return;
    }
    _lastResumeRefresh = now;
    unawaited(refreshStatus());
  }

  /// Schedules a single [Timer] to call [refreshStatus] 5 seconds after the
  /// earliest of [planResetAt] / [dailyCapResetAt] when that reset is within
  /// 24 hours. Cancels and replaces any existing timer on each update.
  void _scheduleResetRefresh(CreditBalance? credits) {
    _resetTimer?.cancel();
    _resetTimer = null;
    if (_disposed || credits == null) return;
    final now = _now();
    final horizon = now.add(const Duration(hours: 24));
    DateTime? earliest;
    final plan = credits.planResetAt;
    if (plan != null && plan.isAfter(now) && !plan.isAfter(horizon)) {
      earliest = plan;
    }
    final cap = credits.dailyCapResetAt;
    if (cap != null && cap.isAfter(now) && !cap.isAfter(horizon)) {
      if (earliest == null || cap.isBefore(earliest)) earliest = cap;
    }
    if (earliest == null) return;
    final delay = earliest.difference(now) + const Duration(seconds: 5);
    if (delay.isNegative) return;
    _resetTimer = Timer(delay, () {
      if (!_disposed) unawaited(refreshStatus());
    });
  }
}

final currentUidProvider = Provider<String?>((ref) => null, dependencies: []);

final storeBillingClientProvider = Provider<StoreBillingClient>(
  (ref) => RevenueCatBillingClient(),
  dependencies: const [],
);

final launchPriceStoreProvider = Provider<LaunchPriceStore>(
  (ref) => FileLaunchPriceStore(),
  dependencies: const [],
);

final subscriptionControllerProvider =
    ChangeNotifierProvider<SubscriptionController>((ref) {
      final controller = SubscriptionController(
        api: ref.watch(workerApiProvider),
        uid: ref.watch(currentUidProvider),
        storeClient: ref.watch(storeBillingClientProvider),
        launchPriceStore: ref.watch(launchPriceStoreProvider),
        onboardingStore: ref.watch(onboardingStoreProvider),
        readTimezone: ref.watch(deviceTimezoneProvider),
      );
      unawaited(controller.initialize());
      return controller;
    }, dependencies: [
      workerApiProvider,
      currentUidProvider,
      storeBillingClientProvider,
      launchPriceStoreProvider,
      onboardingStoreProvider,
      deviceTimezoneProvider,
    ]);
