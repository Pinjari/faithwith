import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/subscription.dart';
import '../core/theme.dart';
import '../core/worker_api.dart';

/// Opens the Help & resources dialog (shared across Profile and over-quota actions).
Future<void> showHelpAndResourcesDialog(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Help & resources'),
      content: const SingleChildScrollView(
        child: Text(
          '• Companion Plus billing & renewals are managed through your Apple '
          'App Store or Google Play account settings.\n\n'
          '• If you are in immediate danger or crisis, contact local emergency '
          'services or a trusted person who can support you right now.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

/// Opens the single Companion Plus paywall modal and refreshes store offerings
/// on open and after returning from checkout.
Future<bool> showCompanionPlusPaywall(
  BuildContext context, {
  required String source,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => CompanionPlusPaywall(source: source),
  );
  return result == true;
}

class CompanionPlusPaywall extends ConsumerStatefulWidget {
  const CompanionPlusPaywall({required this.source, super.key});

  final String source;

  @override
  ConsumerState<CompanionPlusPaywall> createState() =>
      _CompanionPlusPaywallState();
}

class _CompanionPlusPaywallState extends ConsumerState<CompanionPlusPaywall>
    with WidgetsBindingObserver {
  bool _renderedMarked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final sub = ref.read(subscriptionControllerProvider);
      if (!_renderedMarked) {
        _renderedMarked = true;
        unawaited(sub.markPaywallRendered(widget.source));
      }
      unawaited(sub.refreshOnPaywallOpen());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(
        ref.read(subscriptionControllerProvider).refreshAfterCheckoutResume(),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String _storeTermsNotice(StoreOfferingProduct? product) {
    final storeName = (!kIsWeb && Platform.isIOS)
        ? 'Apple App Store'
        : (!kIsWeb && Platform.isAndroid)
        ? 'Google Play'
        : 'your app store';
    if (product != null) {
      return 'Subscription automatically renews every ${product.periodLabel} at '
          '${product.priceString} until canceled at least 24 hours before the '
          'end of the current period. Manage or cancel anytime in $storeName settings.';
    }
    return 'Monthly subscriptions auto-renew until canceled at least 24 hours '
        'before the end of the current period. Manage or cancel anytime in '
        '$storeName settings.';
  }

  Future<void> _openExternal(String rawUrl, String title) async {
    final launcher = ref.read(externalUrlLauncherProvider);
    final uri = Uri.tryParse(rawUrl);
    var launched = false;
    if (uri != null) {
      try {
        launched = await launcher(uri);
      } catch (_) {
        launched = false;
      }
    }
    if (!launched && mounted) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SelectableText(rawUrl),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _showHelp() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Help & support'),
        content: const SingleChildScrollView(
          child: Text(
            'Need help with Companion Plus or billing? Visit your App Store '
            'or Google Play subscription settings to view renewals or cancel '
            'anytime.\n\n'
            'If you or someone near you is in immediate danger or distress, '
            'please contact local emergency services or a trusted person right '
            'now.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _subscribe(SubscriptionController sub) async {
    final activated = await sub.subscribe();
    if (activated && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _restore(SubscriptionController sub) async {
    final restored = await sub.restore();
    if (restored && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sub = ref.watch(subscriptionControllerProvider);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final limits = sub.status?.plusLimits ?? TierLimits.defaultPlus;
    final product = sub.product;
    final canSubscribe = product != null && !sub.isBusy && !sub.isPlus;

    return SingleChildScrollView(
      key: const Key('companion-plus-paywall'),
      padding: EdgeInsets.fromLTRB(
        CompanionTheme.space5,
        CompanionTheme.space2,
        CompanionTheme.space5,
        CompanionTheme.space6 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sub.showNewLowerMonthlyPrice) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Container(
                key: const Key('paywall-lower-price-badge'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(CompanionTheme.radiusSm),
                ),
                child: Text(
                  'New lower monthly price',
                  style: text.labelMedium?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(height: CompanionTheme.space2),
          ],
          Semantics(
            header: true,
            child: Text(
              'Companion Plus',
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: CompanionTheme.space2),
          Text(
            'More room for daily reflection, voice notes, Bible photo study, '
            'and saved prayers.',
            style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: CompanionTheme.space4),
          Container(
            padding: const EdgeInsets.all(CompanionTheme.space4),
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (product != null)
                  Semantics(
                    label:
                        '${product.priceString} per ${product.periodLabel}, auto-renewing monthly',
                    child: Text(
                      '${product.priceString} / ${product.periodLabel}',
                      key: const Key('paywall-price'),
                      style: text.headlineSmall?.copyWith(
                        color: colors.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  )
                else if (sub.loadingProduct)
                  Row(
                    children: [
                      const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Loading store price…',
                          style: text.bodyMedium,
                        ),
                      ),
                    ],
                  )
                else
                  Text(
                    'Store price is currently unavailable.',
                    key: const Key('paywall-price-unavailable'),
                    style: text.titleMedium?.copyWith(color: colors.error),
                  ),
                const SizedBox(height: CompanionTheme.space3),
                if (sub.status?.creditsEnabled == true) ...[
                  _AllowanceLine(
                    icon: Icons.bolt_outlined,
                    text:
                        '${sub.status?.plusWeeklyCredits ?? (sub.isPlus ? sub.status?.usage?.credits?.planLimit : null) ?? CreditPlanDefaults.plusWeeklyCredits} credits every week',
                  ),
                  const SizedBox(height: CompanionTheme.space2),
                  _AllowanceLine(
                    icon: Icons.mic_none_rounded,
                    text:
                        'Up to ${sub.status?.plusDailyCapCredits ?? (sub.isPlus ? sub.status?.usage?.credits?.dailyCapLimit : null) ?? CreditPlanDefaults.plusDailyCapCredits} a day · voice and photos use ${sub.status?.mediaCreditCost ?? CreditPlanDefaults.mediaCost}',
                  ),
                ] else ...[
                  _AllowanceLine(
                    icon: Icons.chat_bubble_outline,
                    text:
                        '${limits.dailyText} text replies per day · '
                        '${limits.monthlyText} per month',
                  ),
                  const SizedBox(height: CompanionTheme.space2),
                  _AllowanceLine(
                    icon: Icons.mic_none_rounded,
                    text:
                        '${limits.dailyMedia} voice or Bible photo turns per day · '
                        '${limits.monthlyMedia} per month',
                  ),
                ],
                const SizedBox(height: CompanionTheme.space2),
                _AllowanceLine(
                  icon: Icons.auto_stories_outlined,
                  text: 'Up to ${limits.activePrayers} active prayers saved',
                ),
                const SizedBox(height: CompanionTheme.space2),
                const _AllowanceLine(
                  icon: Icons.wb_sunny_outlined,
                  text: 'Daily devotional included',
                ),
              ],
            ),
          ),
          const SizedBox(height: CompanionTheme.space3),
          if (sub.uiState == PurchaseUiState.pending)
            _StatusBanner(
              key: const Key('paywall-state-pending'),
              color: colors.secondaryContainer,
              textColor: colors.onSecondaryContainer,
              text:
                  sub.message ??
                  'Payment is pending store confirmation. Companion Plus activates once settled.',
            )
          else if (sub.uiState == PurchaseUiState.awaitingVerification)
            _StatusBanner(
              key: const Key('paywall-state-verifying'),
              color: colors.primaryContainer,
              textColor: colors.onPrimaryContainer,
              text: sub.message ?? 'Confirming your subscription…',
            )
          else if (sub.uiState == PurchaseUiState.error && sub.message != null)
            _StatusBanner(
              key: const Key('paywall-state-error'),
              color: colors.errorContainer,
              textColor: colors.onErrorContainer,
              text: sub.message!,
            )
          else if (sub.message != null)
            _StatusBanner(
              color: colors.surfaceContainerHighest,
              textColor: colors.onSurface,
              text: sub.message!,
            ),
          const SizedBox(height: CompanionTheme.space3),
          Text(
            _storeTermsNotice(product),
            key: const Key('paywall-auto-renew-terms'),
            style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: CompanionTheme.space4),
          FilledButton(
            key: const Key('paywall-subscribe'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: canSubscribe ? () => unawaited(_subscribe(sub)) : null,
            child: Text(switch (sub.uiState) {
              PurchaseUiState.purchasing => 'Starting purchase…',
              PurchaseUiState.pending => 'Payment pending…',
              PurchaseUiState.awaitingVerification => 'Confirming…',
              PurchaseUiState.restoring => 'Restoring…',
              _ => product == null
                  ? 'Subscribe unavailable'
                  : 'Subscribe · ${product.priceString}/${product.periodLabel}',
            }),
          ),
          const SizedBox(height: CompanionTheme.space2),
          OutlinedButton(
            key: const Key('paywall-continue-free'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Continue free'),
          ),
          const SizedBox(height: CompanionTheme.space2),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                key: const Key('paywall-restore'),
                onPressed: sub.isBusy ? null : () => unawaited(_restore(sub)),
                child: const Text('Restore purchases'),
              ),
              TextButton(
                key: const Key('paywall-terms'),
                onPressed: () =>
                    unawaited(_openExternal(companionTermsUrl, 'Terms')),
                child: const Text('Terms'),
              ),
              TextButton(
                key: const Key('paywall-privacy'),
                onPressed: () =>
                    unawaited(_openExternal(companionPrivacyUrl, 'Privacy')),
                child: const Text('Privacy'),
              ),
              TextButton(
                key: const Key('paywall-help'),
                onPressed: () => unawaited(_showHelp()),
                child: const Text('Help'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AllowanceLine extends StatelessWidget {
  const _AllowanceLine({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 18, color: theme.colorScheme.primary),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
      ],
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.color,
    required this.textColor,
    required this.text,
    super.key,
  });

  final Color color;
  final Color textColor;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(CompanionTheme.space3),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(CompanionTheme.radiusSm),
        ),
        child: Text(
          text,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: textColor),
        ),
      ),
    );
  }
}
