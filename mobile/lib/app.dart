import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/bible/bible_repository.dart';
import 'core/bible/bible_sync.dart';
import 'core/motion.dart';
import 'core/navigation.dart';
import 'core/onboarding.dart';
import 'core/onboarding_preferences.dart';
import 'core/subscription.dart';
import 'core/theme.dart';
import 'core/worker_api.dart';
import 'features/bible/bible_screen.dart';
import 'features/companion_mark.dart';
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
      title: 'Faith With',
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

class _HomeState extends ConsumerState<_Home> with WidgetsBindingObserver {
  bool _onboardingDoneLocal = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // A queued preference sync from an offline first run is retried quietly
    // once per launch; the local record is already saved either way.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(ref.read(onboardingSyncServiceProvider).flush());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(subscriptionControllerProvider).handleAppResumed();
      unawaited(ref.read(bibleSyncProvider).syncNow());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_onboardingDoneLocal) return _buildShell();
    final onboardingDone = ref.watch(onboardingCompletedProvider);
    if (onboardingDone.isLoading) {
      return const CompanionSplashScreen();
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
    const titles = ['', 'Prayer Journal', 'Profile', 'Settings', 'Bible'];
    final index = ref.watch(selectedTabProvider);
    final showBible = ref.watch(bibleRepositoryProvider).isFeatureVisible;
    final focused = index == AppTab.chat && ref.watch(chatFocusedProvider);
    final atHome = index == AppTab.chat && !focused;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final appBarDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return PopScope(
      canPop: atHome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: AnimatedSwitcher(
            duration: appBarDuration,
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) =>
                softSwitcherTransition(child, anim, beginOffset: const Offset(-0.18, 0)),
            child: atHome
                ? const SizedBox.shrink(key: ValueKey('no-back'))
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
          ),
          // Keep the Home header visually light: no top-left icon, badge, or logo.
          title: AnimatedSwitcher(
            duration: appBarDuration,
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) =>
                softSwitcherTransition(child, anim, beginOffset: const Offset(0, 0.14)),
            child: focused
                ? const Text('Chat', key: ValueKey('title-chat'))
                : index == AppTab.chat
                ? const SizedBox.shrink(key: ValueKey('title-home'))
                : Text(titles[index], key: ValueKey('title-$index')),
          ),
          actions: [
            _ShellMenu(
              showBible: showBible,
              onBible: () => _go(AppTab.bible),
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
            const SizedBox(width: 6),
          ],
        ),
        body: SafeArea(
          top: false,
          child: _AnimatedTabStack(
            index: index,
            reduceMotion: reduceMotion,
            children: [
              const CompanionScreen(),
              const PrayerJournalScreen(),
              ProfileScreen(
                onSignOut: widget.onSignOut,
                onDeleteAccount: widget.onDeleteAccount,
              ),
              const SettingsScreen(),
              const BibleScreen(),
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
    required this.showBible,
    required this.onBible,
    required this.onJournal,
    required this.onProfile,
    required this.onSettings,
    required this.onNewChat,
    required this.onContinueLast,
  });

  final bool showBible;
  final VoidCallback onBible;
  final VoidCallback onJournal;
  final VoidCallback onProfile;
  final VoidCallback onSettings;
  final VoidCallback onNewChat;
  final VoidCallback onContinueLast;

  void _openMenu(
    BuildContext context,
    ChatMenuActions actions, {
    required bool ambientMotion,
  }) {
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
      if (showBible)
        _FloatingNavItem(
          itemKey: const Key('menu-bible'),
          icon: Icons.menu_book_outlined,
          label: 'Bible',
          enabled: true,
          onTap: onBible,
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
          ambientMotion: ambientMotion,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.watch(chatMenuActionsProvider);
    final ambient = ref.watch(ambientMotionProvider);
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return PressScale(
      child: FloatingDrift(
        enabled: ambient,
        amplitude: 2.2,
        horizontalAmplitude: 0.9,
        period: const Duration(milliseconds: 2800),
        child: Material(
          color: isDark
              ? colors.surfaceContainerHigh
              : colors.surfaceContainerLowest,
          elevation: 2,
          shadowColor: colors.shadow.withValues(alpha: 0.14),
          shape: CircleBorder(
            side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.55)),
          ),
          clipBehavior: Clip.antiAlias,
          child: IconButton(
            key: const Key('top-menu'),
            tooltip: 'Menu',
            icon: const Icon(Icons.menu_rounded),
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: () => _openMenu(
              context,
              actions,
              ambientMotion: ambient,
            ),
          ),
        ),
      ),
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
    this.ambientMotion = false,
  });

  final Rect anchor;
  final List<_FloatingNavItem> items;
  final bool reduceMotion;
  final bool ambientMotion;

  @override
  Color? get barrierColor => Colors.black.withValues(alpha: 0.14);

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss navigation menu';

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 280);

  @override
  Duration get reverseTransitionDuration =>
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
    const shadowPad = 6.0;
    final maxWidth = math.min(264.0, screen.width - edgeMargin * 2);
    final top = math.max(safe.top + 8, anchor.bottom + 6);
    final maxHeight = math.max(
      140.0,
      screen.height - top - safe.bottom - media.viewInsets.bottom - 12,
    );
    final rightEdge = screen.width - anchor.right;
    final leftEdge = anchor.left;

    Widget animatedPill(int index, _FloatingNavItem item) {
      final pill = PressScale(
        child: FloatingDrift(
          enabled: ambientMotion && !reduceMotion,
          amplitude: 2.8,
          horizontalAmplitude: 1.2,
          phase: index * 0.18,
          period: const Duration(milliseconds: 3000),
          child: _FloatingNavPill(
            item: item,
            onSelected: () {
              Navigator.of(context).pop();
              items[index].onTap();
            },
          ),
        ),
      );
      if (reduceMotion) return pill;
      final step = items.length <= 1 ? 0.0 : 0.34 / (items.length - 1);
      final start = index * step;
      final end = (start + 0.66).clamp(0.0, 1.0);
      final progress = CurvedAnimation(
        parent: animation,
        curve: Interval(start, end, curve: Curves.easeOutCubic),
        reverseCurve: Interval(
          (1.0 - end).clamp(0.0, 1.0),
          (1.0 - start).clamp(0.0, 1.0),
          curve: Curves.easeInCubic,
        ),
      );
      return AnimatedBuilder(
        animation: progress,
        builder: (context, child) {
          final t = progress.value;
          final dx = (isRtl ? -12.0 : 12.0) * (1.0 - t);
          final dy = -12.0 * (1.0 - t);
          final scale = 0.90 + 0.10 * t;
          return Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(dx, dy),
              child: Transform.scale(
                alignment: isRtl ? Alignment.topLeft : Alignment.topRight,
                scale: scale,
                child: child,
              ),
            ),
          );
        },
        child: pill,
      );
    }

    final menu = FocusScope(
      autofocus: true,
      child: ConstrainedBox(
        key: const Key('floating-nav-menu'),
        constraints: BoxConstraints(
          maxWidth: maxWidth + shadowPad * 2,
          maxHeight: maxHeight,
        ),
        child: SingleChildScrollView(
          clipBehavior: Clip.none,
          padding: const EdgeInsets.all(shadowPad),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: animatedPill(i, items[i]),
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
          top: top - shadowPad,
          right: isRtl ? null : math.max(edgeMargin - shadowPad, rightEdge - shadowPad),
          left: isRtl ? math.max(edgeMargin - shadowPad, leftEdge - shadowPad) : null,
          child: menu,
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
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  item.icon,
                  size: 20,
                  color: item.enabled ? colors.primary : foreground,
                ),
                const SizedBox(width: 12),
                Flexible(
                  fit: FlexFit.loose,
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

/// Preserves every destination's widget state like [IndexedStack] while
/// cross-fading and gently lifting the incoming destination on tab switches.
class _AnimatedTabStack extends StatefulWidget {
  const _AnimatedTabStack({
    required this.index,
    required this.reduceMotion,
    required this.children,
  });

  final int index;
  final bool reduceMotion;
  final List<Widget> children;

  @override
  State<_AnimatedTabStack> createState() => _AnimatedTabStackState();
}

class _AnimatedTabStackState extends State<_AnimatedTabStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1,
  );
  int? _previousIndex;

  @override
  void didUpdateWidget(_AnimatedTabStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != oldWidget.index) {
      if (widget.reduceMotion) {
        _previousIndex = null;
        _controller.value = 1;
      } else {
        _previousIndex = oldWidget.index;
        _controller.forward(from: 0).whenComplete(() {
          if (mounted) setState(() => _previousIndex = null);
        });
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = widget.reduceMotion
            ? 1.0
            : Curves.easeOutCubic.transform(_controller.value);
        return Stack(
          fit: StackFit.expand,
          children: [
            for (var i = 0; i < widget.children.length; i++)
              _buildPane(i, t),
          ],
        );
      },
    );
  }

  Widget _buildPane(int i, double t) {
    final current = i == widget.index;
    final leaving = i == _previousIndex && !current && t < 1.0;
    final visible = current || leaving;
    final animate =
        !widget.reduceMotion &&
        (leaving || (current && _previousIndex != null));
    final opacity = !visible
        ? 0.0
        : (!animate ? 1.0 : (current ? t : 1.0 - t));
    final dy = animate && current ? (1.0 - t) * 14.0 : 0.0;
    final scale = animate && current ? (0.985 + 0.015 * t) : 1.0;
    return Offstage(
      offstage: !visible,
      child: TickerMode(
        enabled: visible,
        child: IgnorePointer(
          ignoring: !current,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(0, dy),
              child: Transform.scale(
                scale: scale,
                child: widget.children[i],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
