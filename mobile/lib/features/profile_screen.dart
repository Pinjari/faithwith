import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import '../core/worker_api.dart';
import 'settings_screen.dart' show profileDataProvider;

export 'settings_screen.dart' show replyLanguageProvider;

/// Profile destination: identity and account actions. Preferences and privacy
/// live in their own Settings destination.
class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({this.onSignOut, super.key});

  final Future<void> Function()? onSignOut;

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _signingOut = false;

  Future<void> _signOut() async {
    final signOut = widget.onSignOut;
    if (signOut == null || _signingOut) return;
    setState(() => _signingOut = true);
    try {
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

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(workerApiProvider);
    final profile = api == null ? null : ref.watch(profileDataProvider);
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
    final name = (current?['displayName'] as String?)?.trim();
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
                if (widget.onSignOut != null) ...[
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('profile-sign-out'),
                    leading: Icon(Icons.logout, color: colors.error),
                    title: Text(
                      'Sign out',
                      style: TextStyle(color: colors.error),
                    ),
                    enabled: !_signingOut,
                    onTap: _signOut,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
