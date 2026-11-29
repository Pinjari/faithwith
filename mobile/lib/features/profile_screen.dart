import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/subscription.dart';
import '../core/theme.dart';
import '../core/worker_api.dart';
import 'companion_mark.dart';
import 'credit_pack_sheet.dart';
import 'paywall_sheet.dart';
import 'settings_screen.dart' show profileDataProvider;

export 'settings_screen.dart' show replyLanguageProvider;

/// Profile destination: identity, Companion Plus plan & usage, billing
/// management, help, and account actions.
class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({this.onSignOut, this.onDeleteAccount, super.key});

  final Future<void> Function()? onSignOut;
  final Future<void> Function(WorkerApi api)? onDeleteAccount;

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _signingOut = false;
  bool _deletingAccount = false;

  Future<void> _signOut() async {
    final signOut = widget.onSignOut;
    if (signOut == null || _signingOut) return;
    setState(() => _signingOut = true);
    try {
      await ref.read(subscriptionControllerProvider).prepareForSignOut();
      await signOut();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not sign out. Try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  Future<void> _openExternalUrl(
    String url, {
    required String fallbackTitle,
    required String fallbackMessage,
  }) async {
    final uri = Uri.tryParse(url);
    var launched = false;
    if (uri != null) {
      try {
        launched = await ref.read(externalUrlLauncherProvider)(uri);
      } catch (_) {
        launched = false;
      }
    }
    if (!launched && mounted) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(fallbackTitle),
          content: SelectableText(fallbackMessage),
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

  Future<void> _openManageSubscription(SubscriptionController sub) async {
    final url = sub.manageSubscriptionUrl();
    if (url == null) return;
    await _openExternalUrl(
      url,
      fallbackTitle: 'Manage subscription',
      fallbackMessage:
          'Open your store subscription settings to manage or cancel:\n$url',
    );
  }

  Future<void> _showHelp() => showHelpAndResourcesDialog(context);

  Future<void> _deleteAccount(WorkerApi api, SubscriptionController sub) async {
    if (_deletingAccount) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete account?'),
        content: const Text(
          'This permanently deletes your profile, Chat history, Prayer Journal, '
          'and saved notes.\n\n'
          'Deleting your app account does not automatically cancel an active '
          'App Store or Google Play subscription. Cancel in your store settings '
          'if you do not want future renewals.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          if (sub.manageSubscriptionUrl() != null)
            TextButton(
              onPressed: () {
                Navigator.of(context).pop(false);
                unawaited(_openManageSubscription(sub));
              },
              child: const Text('Manage subscription'),
            ),
          FilledButton(
            key: const Key('confirm-delete-account'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingAccount = true);
    try {
      if (widget.onDeleteAccount != null) {
        await widget.onDeleteAccount!(api);
      } else {
        await api.deleteAccount();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Account deleted.')),
          );
        }
      }
    } catch (error) {
      if (mounted) {
        final message = error is AccountDeleteReauthException
            ? AccountDeleteReauthException.message
            : requestError(error);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _deletingAccount = false);
    }
  }

  String _planStatusSubtitle(BillingStatus st, bool use24Hour) {
    if (!st.isPro) {
      return switch (st.status) {
        'billing_retry' => 'Free · Payment issue on previous subscription',
        'refunded' => 'Free · Previous subscription refunded',
        'expired' => 'Free · Previous subscription expired',
        _ => 'Free plan',
      };
    }
    final exp = st.proExpiresAt != null
        ? formatResetTime(st.proExpiresAt, use24Hour: use24Hour)
        : null;
    return switch (st.status) {
      'canceled' =>
        exp == null ? 'Active until period end' : 'Canceled · access until $exp',
      'grace' =>
        exp == null ? 'Grace period · update payment method' : 'Grace period until $exp',
      _ => exp == null ? 'Active · renews monthly' : 'Active · renews $exp',
    };
  }

  String _storeManageLabel(String? store) => switch (store) {
    'app_store' => 'Manage in App Store',
    'play_store' => 'Manage in Google Play',
    _ => 'Manage subscription',
  };

  String _creditsBreakdownLine(
    CreditBalance credits, {
    required bool isPlus,
  }) {
    final planPart = isPlus
        ? '${credits.planRemaining} of ${credits.planLimit} this week · '
              '${credits.dailyCapRemaining ?? 0} left today'
        : '${credits.planRemaining} of ${credits.planLimit} today';
    if (credits.bonusRemaining > 0) {
      return '$planPart · + ${credits.bonusRemaining} bought credits';
    }
    return planPart;
  }

  String? _creditsResetLine(
    CreditBalance credits,
    UsageSnapshot usage, {
    required bool use24Hour,
  }) {
    if (usage.isPro) {
      final capReset = credits.dailyCapResetAt;
      final weekReset = credits.planResetAt;
      if (capReset != null && weekReset != null) {
        return 'Daily cap resets ${formatResetTime(capReset, use24Hour: use24Hour)} · '
            'Weekly resets ${formatResetTime(weekReset, use24Hour: use24Hour)}';
      }
      if (weekReset != null) {
        return 'Weekly resets ${formatResetTime(weekReset, use24Hour: use24Hour)}';
      }
      if (capReset != null) {
        return 'Daily cap resets ${formatResetTime(capReset, use24Hour: use24Hour)}';
      }
      return null;
    }
    final resetAt = credits.planResetAt ?? usage.dailyResetAt;
    if (resetAt == null) return null;
    return 'Resets ${formatResetTime(resetAt, use24Hour: use24Hour)}';
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(workerApiProvider);
    final profile = api == null ? null : ref.watch(profileDataProvider);
    final sub = ref.watch(subscriptionControllerProvider);
    if (profile?.isLoading == true && !profile!.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    if (profile?.hasError == true) {
      return Center(
        child: TextButton(
          onPressed: () => ref.invalidate(profileDataProvider),
          child: const Text('Could not load account · Retry'),
        ),
      );
    }
    final current = profile?.valueOrNull;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final name = (current?['displayName'] as String?)?.trim();
    final billing = sub.status;
    final usage = billing?.usage;
    final canUpgrade =
        api != null &&
        billing != null &&
        billing.sellingEnabled &&
        !billing.isPro &&
        !billing.safetySuppressed;
    final canBuyCredits = api != null && canShowCreditPackSheet(sub);
    final credits = usage?.credits;
    final showCreditsUsage =
        usage != null && credits != null && !(billing?.safetySuppressed ?? false);
    final canManage =
        api != null &&
        billing != null &&
        (billing.isPro || billing.store != null);

    return SingleChildScrollView(
      key: const Key('profile-scroll'),
      padding: const EdgeInsets.fromLTRB(
        CompanionTheme.space5,
        CompanionTheme.space4,
        CompanionTheme.space5,
        CompanionTheme.space6,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (api != null) ...[
            Padding(
              padding: const EdgeInsets.only(
                left: 4,
                bottom: CompanionTheme.space2,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  'Plan & usage',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            Card(
              key: const Key('profile-plan-card'),
              margin: EdgeInsets.zero,
              elevation: 0,
              color: theme.brightness == Brightness.dark
                  ? colors.surfaceContainer
                  : colors.surfaceContainerLowest,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
                side: BorderSide(
                  color: colors.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                    key: const Key('profile-plan-status'),
                    leading: Icon(
                      billing?.isPro == true
                          ? Icons.workspace_premium_outlined
                          : Icons.eco_outlined,
                      color: colors.primary,
                    ),
                    title: Text(
                      billing?.isPro == true ? 'Companion Plus' : 'Free plan',
                    ),
                    subtitle: Text(
                      billing == null
                          ? 'Checking plan status…'
                          : _planStatusSubtitle(billing, use24Hour),
                    ),
                    trailing: IconButton(
                      key: const Key('profile-refresh-billing'),
                      tooltip: 'Refresh plan status',
                      onPressed: sub.loadingStatus || sub.isBusy
                          ? null
                          : () => unawaited(sub.verifyWithServer()),
                      icon: sub.loadingStatus ||
                              sub.uiState == PurchaseUiState.awaitingVerification
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh),
                    ),
                  ),
                  if (usage != null) ...[
                    const Divider(height: 1),
                    Padding(
                      key: const Key('profile-usage-summary'),
                      padding: const EdgeInsets.all(CompanionTheme.space4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (showCreditsUsage) ...[
                            Text(
                              'Credits: ${credits.totalAvailable} available',
                              key: const Key('profile-credits-available'),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _creditsBreakdownLine(
                                credits,
                                isPlus: usage.isPro,
                              ),
                              key: const Key('profile-credits-breakdown'),
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Active prayers: ${usage.activePrayersCount} of ${usage.activePrayersLimit}',
                              style: theme.textTheme.bodyMedium,
                            ),
                            if (_creditsResetLine(
                                  credits,
                                  usage,
                                  use24Hour: use24Hour,
                                )
                                case final resetLine?) ...[
                              const SizedBox(height: 6),
                              Text(
                                resetLine,
                                key: const Key('profile-credits-reset'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ] else if (credits == null) ...[
                            Text(
                              'Text replies remaining: '
                              '${usage.dailyTextRemaining} of ${usage.dailyTextLimit} today · '
                              '${usage.monthlyTextRemaining} of ${usage.monthlyTextLimit} this month',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Voice & photo remaining: '
                              '${usage.dailyMediaRemaining} of ${usage.dailyMediaLimit} today · '
                              '${usage.monthlyMediaRemaining} of ${usage.monthlyMediaLimit} this month',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Active prayers: ${usage.activePrayersCount} of ${usage.activePrayersLimit}',
                              style: theme.textTheme.bodyMedium,
                            ),
                            if (usage.dailyResetAt != null ||
                                usage.monthlyResetAt != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                'Daily resets ${formatResetTime(usage.dailyResetAt, use24Hour: use24Hour)} · '
                                'Monthly resets ${formatResetTime(usage.monthlyResetAt, use24Hour: use24Hour)}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ] else ...[
                            Text(
                              'Active prayers: ${usage.activePrayersCount} of ${usage.activePrayersLimit}',
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  if (canBuyCredits) ...[
                    const Divider(height: 1),
                    ListTile(
                      key: const Key('profile-get-more-credits'),
                      leading: Icon(
                        Icons.add_circle_outline,
                        color: colors.primary,
                      ),
                      title: const Text('Get more credits'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => unawaited(
                        showCreditPackSheet(context, source: 'profile'),
                      ),
                    ),
                  ],
                  if (canUpgrade) ...[
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.all(CompanionTheme.space3),
                      child: FilledButton(
                        key: const Key('profile-upgrade'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                        ),
                        onPressed: () => unawaited(
                          showCompanionPlusPaywall(
                            context,
                            source: 'profile',
                          ),
                        ),
                        child: const Text('Upgrade to Companion Plus'),
                      ),
                    ),
                  ],
                  if (canManage) ...[
                    const Divider(height: 1),
                    ListTile(
                      key: const Key('profile-manage-subscription'),
                      leading: const Icon(Icons.open_in_new),
                      title: Text(_storeManageLabel(billing.store)),
                      subtitle: const Text(
                        'View renewals or cancel in your store settings.',
                      ),
                      onTap: () => unawaited(_openManageSubscription(sub)),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: CompanionTheme.space5),
          ],
          Padding(
            padding: const EdgeInsets.only(
              left: 4,
              bottom: CompanionTheme.space2,
            ),
            child: Semantics(
              header: true,
              child: Text(
                'Account',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: theme.brightness == Brightness.dark
                ? colors.surfaceContainer
                : colors.surfaceContainerLowest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
              side: BorderSide(
                color: colors.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: colors.primaryContainer,
                    foregroundColor: colors.onPrimaryContainer,
                    child: const Icon(Icons.person_outline),
                  ),
                  title: Text(
                    name == null || name.isEmpty
                        ? (api == null ? 'Offline preview' : 'Signed in')
                        : name,
                  ),
                  subtitle: Text(
                    api == null
                        ? 'Changes are kept for this preview session.'
                        : 'Your account and preferences sync when online.',
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  key: const Key('profile-help'),
                  leading: const Icon(Icons.help_outline),
                  title: const Text('Help & resources'),
                  onTap: () => unawaited(_showHelp()),
                ),
                const Divider(height: 1),
                ListTile(
                  key: const Key('profile-privacy-policy'),
                  leading: const Icon(Icons.privacy_tip_outlined),
                  title: const Text('Privacy Policy'),
                  onTap: () => unawaited(
                    _openExternalUrl(
                      companionPrivacyUrl,
                      fallbackTitle: 'Privacy Policy',
                      fallbackMessage:
                          'Open in your browser:\n$companionPrivacyUrl',
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  key: const Key('profile-terms-of-use'),
                  leading: const Icon(Icons.description_outlined),
                  title: const Text('Terms of Use'),
                  onTap: () => unawaited(
                    _openExternalUrl(
                      companionTermsUrl,
                      fallbackTitle: 'Terms of Use',
                      fallbackMessage:
                          'Open in your browser:\n$companionTermsUrl',
                    ),
                  ),
                ),
                if (widget.onSignOut != null) ...[
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('profile-sign-out'),
                    leading: Icon(Icons.logout, color: colors.error),
                    title: Text(
                      'Sign out',
                      style: TextStyle(color: colors.error),
                    ),
                    enabled: !_signingOut && !_deletingAccount,
                    onTap: _signOut,
                  ),
                ],
                if (api != null) ...[
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('profile-delete-account'),
                    leading: Icon(Icons.delete_forever_outlined, color: colors.error),
                    title: Text(
                      'Delete account',
                      style: TextStyle(color: colors.error),
                    ),
                    subtitle: const Text(
                      'Permanently removes your app data.',
                    ),
                    enabled: !_deletingAccount && !_signingOut,
                    onTap: () => unawaited(_deleteAccount(api, sub)),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: CompanionTheme.space5),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const CompanionMark(size: 28, rounded: true),
              const SizedBox(width: 10),
              Text(
                'Faith With',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
