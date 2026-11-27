import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/navigation.dart';
import 'core/onboarding.dart';
import 'core/onboarding_preferences.dart';
import 'core/theme.dart';
import 'core/worker_api.dart';
import 'features/companion_screen.dart';
import 'features/onboarding/onboarding_story_flow.dart';
import 'features/prayer_journal_screen.dart';
import 'features/profile_screen.dart';
import 'features/settings_screen.dart';

class CompanionApp extends StatelessWidget {
  const CompanionApp({this.onSignOut, this.onDeleteAccount, super.key});

  final Future<void> Function()? onSignOut;
  final Future<void> Function(WorkerApi api)? onDeleteAccount;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Christian Companion',
      theme: CompanionTheme.light(),
      darkTheme: CompanionTheme.dark(),
      // Follow the system setting: a calm app should not fight the phone's
      // own light or dark preference.
      themeMode: ThemeMode.system,
      home: _Home(onSignOut: onSignOut, onDeleteAccount: onDeleteAccount),
    );
  }
}

class _Home extends ConsumerStatefulWidget {
  const _Home({this.onSignOut, this.onDeleteAccount});
  final Future<void> Function()? onSignOut;
  final Future<void> Function(WorkerApi api)? onDeleteAccount;

  @override
  ConsumerState<_Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<_Home> {
  bool _onboardingDoneLocal = false;

  @override
  void initState() {
    super.initState();
    // A queued preference sync from an offline first run is retried quietly
    // once per launch; the local record is already saved either way.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(ref.read(onboardingSyncServiceProvider).flush());
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_onboardingDoneLocal) return _buildShell();
    final onboardingDone = ref.watch(onboardingCompletedProvider);
    if (onboardingDone.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (onboardingDone.valueOrNull != true) {
      return OnboardingStoryFlow(onDone: _completeOnboarding);
    }
    return _buildShell();
  }

  void _completeOnboarding() {
    setState(() => _onboardingDoneLocal = true);
    unawaited(ref.read(onboardingStoreProvider).markCompleted());
    ref.invalidate(onboardingCompletedProvider);
  }

  void _go(int tab) {
    ref.read(selectedTabProvider.notifier).state = tab;
  }

  /// Back closes the keyboard first, then returns to Home (from focused Chat,
  /// Journal, Profile, or Settings). It never skips a step.
  void _back() {
    if (MediaQuery.viewInsetsOf(context).bottom > 0) {
      FocusManager.instance.primaryFocus?.unfocus();
      return;
    }
    if (ref.read(selectedTabProvider) != AppTab.chat) {
      _go(AppTab.chat);
      return;
    }
    ref.read(chatFocusedProvider.notifier).state = false;
  }

  Widget _buildShell() {
    const titles = ['', 'Prayer Journal', 'Profile', 'Settings'];
    final index = ref.watch(selectedTabProvider);
    final focused = index == AppTab.chat && ref.watch(chatFocusedProvider);
    final atHome = index == AppTab.chat && !focused;
    return PopScope(
      canPop: atHome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: atHome
              ? null
              : IconButton(
                  key: Key(focused ? 'chat-back-home' : 'shell-back-home'),
                  tooltip: 'Back to Home',
                  icon: const BackButtonIcon(),
                  onPressed: () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    if (index != AppTab.chat) {
                      _go(AppTab.chat);
                    } else {
                      ref.read(chatFocusedProvider.notifier).state = false;
                    }
                  },
                ),
          // Keep the Home header visually light: no top-left icon, badge, or logo.
          title: focused
              ? const Text('Chat')
              : index == AppTab.chat
              ? null
              : Text(titles[index]),
          actions: [
            _ShellMenu(
              onJournal: () => _go(AppTab.journal),
              onProfile: () => _go(AppTab.profile),
              onSettings: () => _go(AppTab.settings),
              onNewChat: () {
                _go(AppTab.chat);
                ref.read(chatMenuActionsProvider).newChat();
              },
              onContinueLast: () {
                _go(AppTab.chat);
                ref.read(chatMenuActionsProvider).continueLast();
              },
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: SafeArea(
          top: false,
          child: IndexedStack(
            index: index,
            children: [
              const CompanionScreen(),
              const PrayerJournalScreen(),
              ProfileScreen(
                onSignOut: widget.onSignOut,
                onDeleteAccount: widget.onDeleteAccount,
              ),
              const SettingsScreen(),
            ],
          ),
        ),
      ),
    );
  }
}

/// Top-bar trigger opening a floating group of rounded navigation items
/// anchored to the trigger button.
class _ShellMenu extends ConsumerWidget {
  const _ShellMenu({
    required this.onJournal,
    required this.onProfile,
    required this.onSettings,
    required this.onNewChat,
    required this.onContinueLast,
  });

  final VoidCallback onJournal;
  final VoidCallback onProfile;
  final VoidCallback onSettings;
  final VoidCallback onNewChat;
  final VoidCallback onContinueLast;

  void _openMenu(BuildContext context, ChatMenuActions actions) {
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final anchor = Rect.fromLTWH(
      topLeft.dx,
      topLeft.dy,
      box.size.width,
      box.size.height,
    );
    final items = <_FloatingNavItem>[
      _FloatingNavItem(
        itemKey: const Key('menu-new-chat'),
        icon: Icons.add_comment_outlined,
        label: 'New chat',
        enabled: actions.canNewChat,
        onTap: onNewChat,
      ),
      if (actions.canContinueLast)
        _FloatingNavItem(
          itemKey: const Key('menu-continue'),
          icon: Icons.history,
          label: 'Continue last chat',
          enabled: true,
          onTap: onContinueLast,
        ),
      _FloatingNavItem(
        itemKey: const Key('menu-journal'),
        icon: Icons.auto_stories_outlined,
        label: 'Prayer Journal',
        enabled: true,
        onTap: onJournal,
      ),
      _FloatingNavItem(
        itemKey: const Key('menu-profile'),
        icon: Icons.account_circle_outlined,
        label: 'Profile',
        enabled: true,
        onTap: onProfile,
      ),
      _FloatingNavItem(
        itemKey: const Key('menu-settings'),
        icon: Icons.settings_outlined,
        label: 'Settings',
        enabled: true,
        onTap: onSettings,
      ),
    ];
    unawaited(
      Navigator.of(context).push(
        _FloatingNavRoute(
          anchor: anchor,
          items: items,
          reduceMotion: MediaQuery.disableAnimationsOf(context),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.watch(chatMenuActionsProvider);
    return IconButton(
      key: const Key('top-menu'),
      tooltip: 'Menu',
      icon: const Icon(Icons.menu_rounded),
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      onPressed: () => _openMenu(context, actions),
    );
  }
}

class _FloatingNavItem {
  const _FloatingNavItem({
    required this.itemKey,
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final Key itemKey;
  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;
}

class _FloatingNavRoute extends PopupRoute<void> {
  _FloatingNavRoute({
    required this.anchor,
    required this.items,
    required this.reduceMotion,
  });

  final Rect anchor;
  final List<_FloatingNavItem> items;
  final bool reduceMotion;

  @override
  Color? get barrierColor => Colors.black.withValues(alpha: 0.14);

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss navigation menu';

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 170);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final safe = media.padding;
    final screen = media.size;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    const edgeMargin = 12.0;
    final maxWidth = math.min(264.0, screen.width - edgeMargin * 2);
    final top = math.max(safe.top + 8, anchor.bottom + 6);
    final maxHeight = math.max(
      140.0,
      screen.height - top - safe.bottom - media.viewInsets.bottom - 12,
    );
    final rightEdge = screen.width - anchor.right;
    final leftEdge = anchor.left;

    final menu = FocusScope(
      autofocus: true,
      child: ConstrainedBox(
        key: const Key('floating-nav-menu'),
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                _FloatingNavPill(
                  item: items[i],
                  onSelected: () {
                    Navigator.of(context).pop();
                    items[i].onTap();
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => Navigator.of(context).pop(),
            child: const SizedBox.expand(),
          ),
        ),
        Positioned(
          top: top,
          right: isRtl ? null : math.max(edgeMargin, rightEdge),
          left: isRtl ? math.max(edgeMargin, leftEdge) : null,
          child: FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            ),
            child: ScaleTransition(
              alignment: isRtl ? Alignment.topLeft : Alignment.topRight,
              scale: Tween<double>(begin: 0.94, end: 1.0).animate(
                CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
              ),
              child: menu,
            ),
          ),
        ),
      ],
    );
  }
}

class _FloatingNavPill extends StatelessWidget {
  const _FloatingNavPill({required this.item, required this.onSelected});

  final _FloatingNavItem item;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final foreground = item.enabled
        ? colors.onSurface
        : colors.onSurface.withValues(alpha: 0.38);
    return Material(
      color: isDark ? colors.surfaceContainerHigh : colors.surfaceContainerLowest,
      elevation: 3,
      shadowColor: colors.shadow.withValues(alpha: 0.14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: item.itemKey,
        onTap: item.enabled ? onSelected : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(
                  item.icon,
                  size: 20,
                  color: item.enabled ? colors.primary : foreground,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
