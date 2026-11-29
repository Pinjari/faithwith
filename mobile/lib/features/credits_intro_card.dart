import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/credits_intro.dart';
import '../core/subscription.dart';
import '../core/worker_api.dart';

/// A one-time dismissible card shown at the top of the chat screen the first
/// time a signed-in user sees `usage.credits`.
///
/// Free: "You get 3 free credits every day. A message uses 1, a voice note or
/// photo uses 2."
/// Plus: "Companion Plus gives you 140 credits every week (up to 40 a day). A
/// message uses 1, a voice note or photo uses 2."
///
/// Uses real numbers from [CreditBalance] when present, falling back to
/// [CreditPlanDefaults].
class CreditsIntroCard extends ConsumerStatefulWidget {
  const CreditsIntroCard({super.key});

  @override
  ConsumerState<CreditsIntroCard> createState() => _CreditsIntroCardState();
}

class _CreditsIntroCardState extends ConsumerState<CreditsIntroCard> {
  bool _dismissed = false;

  @override
  Widget build(BuildContext context) {
    if (_dismissed) return const SizedBox.shrink();

    final sub = ref.watch(subscriptionControllerProvider);
    if (sub.api == null || sub.uid == null) return const SizedBox.shrink();
    final status = sub.status;
    if (status == null) return const SizedBox.shrink();
    if (status.safetySuppressed) return const SizedBox.shrink();
    final credits = status.usage?.credits;
    if (credits == null) return const SizedBox.shrink();

    final introSeen = ref.watch(creditsIntroSeenProvider);
    if (introSeen.valueOrNull == true) return const SizedBox.shrink();
    if (introSeen.isLoading) return const SizedBox.shrink();

    final isPlus = status.isPro;
    final costText =
        credits.costText ?? status.textCreditCost ?? CreditPlanDefaults.textCost;
    final costMedia =
        credits.costMedia ??
        status.mediaCreditCost ??
        CreditPlanDefaults.mediaCost;

    final String explanation;
    if (isPlus) {
      final weeklyCredits = credits.planLimit > 0
          ? credits.planLimit
          : (status.plusWeeklyCredits ?? CreditPlanDefaults.plusWeeklyCredits);
      final dailyCap = credits.dailyCapLimit ?? (status.plusDailyCapCredits ?? CreditPlanDefaults.plusDailyCapCredits);
      explanation = 'Companion Plus gives you $weeklyCredits credits every week'
          ' (up to $dailyCap a day).'
          ' A message uses $costText, a voice note or photo uses $costMedia.';
    } else {
      final dailyCredits = credits.planLimit > 0
          ? credits.planLimit
          : CreditPlanDefaults.freeDailyCredits;
      explanation = 'You get $dailyCredits free credits every day.'
          ' A message uses $costText, a voice note or photo uses $costMedia.';
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Card(
      key: const Key('credits-intro-card'),
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: colors.secondaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.auto_awesome,
              size: 20,
              color: colors.onSecondaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                explanation,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSecondaryContainer,
                ),
              ),
            ),
            IconButton(
              key: const Key('credits-intro-dismiss'),
              tooltip: 'Dismiss',
              onPressed: _dismiss,
              icon: Icon(
                Icons.close,
                size: 18,
                color: colors.onSecondaryContainer,
              ),
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _dismiss() async {
    setState(() => _dismissed = true);
    await ref.read(creditsIntroStoreProvider).markSeen();
    if (mounted) ref.invalidate(creditsIntroSeenProvider);
  }
}
