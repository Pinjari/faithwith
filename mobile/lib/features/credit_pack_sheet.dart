import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/subscription.dart';
import '../core/theme.dart';
import '../core/worker_api.dart';
import 'paywall_sheet.dart';

typedef MatchedCreditPack = ({
  CreditPackInfo info,
  StoreOfferingProduct product,
});

List<MatchedCreditPack> matchCreditPacks(
  BillingStatus? status,
  List<StoreOfferingProduct> storeProducts,
) {
  if (status == null || !status.creditsEnabled || status.safetySuppressed) {
    return const [];
  }
  if (status.creditPacks.isEmpty || storeProducts.isEmpty) {
    return const [];
  }
  final byProductId = <String, StoreOfferingProduct>{
    for (final product in storeProducts) product.productId: product,
  };
  return [
    for (final info in status.creditPacks)
      if (byProductId[info.productId] case final product?)
        (info: info, product: product),
  ];
}

bool canShowCreditPackSheet(SubscriptionController sub) {
  final status = sub.status;
  if (status == null || !status.creditsEnabled || status.safetySuppressed) {
    return false;
  }
  return matchCreditPacks(status, sub.creditPacks).isNotEmpty;
}

Future<bool> showCreditPackSheet(
  BuildContext context, {
  required String source,
}) async {
  final sub = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(subscriptionControllerProvider);
  final status = sub.status;
  if (status == null ||
      !status.creditsEnabled ||
      status.safetySuppressed ||
      status.creditPacks.isEmpty) {
    return false;
  }
  if (sub.creditPacks.isEmpty && !sub.loadingCreditPacks) {
    await sub.loadCreditPacks();
    if (!context.mounted) return false;
  }
  if (!canShowCreditPackSheet(sub)) return false;

  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => CreditPackSheet(source: source),
  );
  return result == true;
}

class CreditPackSheet extends ConsumerStatefulWidget {
  const CreditPackSheet({required this.source, super.key});

  final String source;

  @override
  ConsumerState<CreditPackSheet> createState() => _CreditPackSheetState();
}

class _CreditPackSheetState extends ConsumerState<CreditPackSheet> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final sub = ref.read(subscriptionControllerProvider);
      if (sub.creditPacks.isEmpty && !sub.loadingCreditPacks) {
        unawaited(sub.loadCreditPacks());
      }
      unawaited(sub.refreshStatus());
    });
  }

  Future<void> _buyPack(
    SubscriptionController sub,
    StoreOfferingProduct product,
  ) async {
    final ok = await sub.buyCreditPack(product);
    if (ok && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sub = ref.watch(subscriptionControllerProvider);
    final status = sub.status;
    final packs = matchCreditPacks(status, sub.creditPacks);
    if (status == null ||
        !status.creditsEnabled ||
        status.safetySuppressed ||
        packs.isEmpty) {
      return const SizedBox.shrink(key: Key('credit-pack-sheet-hidden'));
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final weeklyCredits =
        status.plusWeeklyCredits ?? CreditPlanDefaults.plusWeeklyCredits;

    return SingleChildScrollView(
      key: const Key('credit-pack-sheet'),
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
          Semantics(
            header: true,
            child: Text(
              'Get more credits',
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(height: CompanionTheme.space4),
          if (!sub.isPlus) ...[
            Card(
              key: const Key('credit-pack-plus-card'),
              margin: EdgeInsets.zero,
              elevation: 0,
              color: colors.primaryContainer.withValues(alpha: 0.45),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
                side: BorderSide(color: colors.primary.withValues(alpha: 0.4)),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: CompanionTheme.space4,
                  vertical: CompanionTheme.space2,
                ),
                leading: Icon(
                  Icons.workspace_premium_outlined,
                  color: colors.primary,
                ),
                title: Text(
                  'Companion Plus: $weeklyCredits credits every week',
                  style: text.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
                trailing: Icon(Icons.chevron_right, color: colors.primary),
                onTap: sub.isBusy
                    ? null
                    : () => unawaited(
                        showCompanionPlusPaywall(
                          context,
                          source: 'credit_packs',
                        ),
                      ),
              ),
            ),
            const SizedBox(height: CompanionTheme.space3),
          ],
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
              side: BorderSide(color: colors.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < packs.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _CreditPackRow(
                    key: Key('credit-pack-row-${packs[i].info.id}'),
                    credits: sub.isPlus
                        ? packs[i].info.plusCredits
                        : packs[i].info.freeCredits,
                    priceString: packs[i].product.priceString,
                    enabled: !sub.isBusy,
                    onTap: () => unawaited(_buyPack(sub, packs[i].product)),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: CompanionTheme.space3),
          Text(
            'Credits never expire. A message uses 1 credit, a voice note or photo uses 2.',
            key: const Key('credit-pack-footnote'),
            style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
          if (sub.message != null) ...[
            const SizedBox(height: CompanionTheme.space3),
            Container(
              key: const Key('credit-pack-status-banner'),
              padding: const EdgeInsets.all(CompanionTheme.space3),
              decoration: BoxDecoration(
                color: sub.uiState == PurchaseUiState.error
                    ? colors.errorContainer
                    : colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(CompanionTheme.radiusSm),
              ),
              child: Text(
                sub.message!,
                style: text.bodySmall?.copyWith(
                  color: sub.uiState == PurchaseUiState.error
                      ? colors.onErrorContainer
                      : colors.onSurface,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CreditPackRow extends StatelessWidget {
  const _CreditPackRow({
    required this.credits,
    required this.priceString,
    required this.enabled,
    required this.onTap,
    super.key,
  });

  final int credits;
  final String priceString;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    return ListTile(
      enabled: enabled,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: CompanionTheme.space4,
        vertical: CompanionTheme.space2,
      ),
      title: Text(
        '$credits credits',
        style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
      trailing: FilledButton.tonal(
        onPressed: enabled ? onTap : null,
        child: Text(priceString),
      ),
      onTap: enabled ? onTap : null,
      iconColor: colors.primary,
    );
  }
}
