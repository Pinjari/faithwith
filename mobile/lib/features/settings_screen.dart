import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/audio_focus.dart';
import '../core/bible/bible_repository.dart';
import '../core/chat_time.dart';
import 'bible/bible_theme.dart';
import 'bible/bible_versions_sheet.dart';
import '../core/live_call/live_call_controller.dart'
    show
        liveCallEnabledProvider,
        liveCallTransportModeProvider,
        liveCallTypedModeProvider;
import '../core/live_call/live_call_haptics.dart';
import '../core/live_call/live_call_voice.dart';
import '../core/live_call/live_call_voice_preview.dart';
import '../core/live_call/voice_continuity.dart';
import '../core/motion.dart';
import '../core/reply_language.dart';
import '../core/theme.dart';
import '../core/worker_api.dart';
import 'companion_mark.dart';
import 'companion_screen.dart' show chatHistoryClearedProvider;
import 'noah_notes_screen.dart';

export '../core/reply_language.dart'
    show profileDataProvider, replyLanguageProvider;

const _traditions = {
  'general': 'General Christian',
  'catholic': 'Catholic',
  'protestant': 'Protestant',
  'orthodox': 'Orthodox',
};
const _languages = supportedReplyLanguages;

/// Settings destination: Preferences (Live Call voice & preview, haptics,
/// voice continuity, companion reply style) and Privacy (Chat history, Noah's
/// notes, and how your voice is handled).
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  String? _tradition;
  String? _translation;
  String? _language;
  bool _saving = false;
  bool _deleting = false;

  Future<void> _save(WorkerApi api, Json? current) async {
    setState(() => _saving = true);
    try {
      final lang =
          _language ?? (current?['preferredLanguage'] as String?) ?? 'en';
      await api.saveProfile({
        'displayName': current?['displayName'],
        'preferredLanguage': lang,
        'denomination': _tradition ?? current?['denomination'] ?? 'general',
        'preferredTranslation':
            _translation ?? current?['preferredTranslation'] ?? 'BSB',
      });
      if (!mounted) return;
      ref.read(selectedReplyLanguageProvider.notifier).state = lang;
      ref.invalidate(profileDataProvider);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Preferences saved.')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(requestError(error))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _chatPrivacy(WorkerApi api) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Chat privacy'),
        content: const Text(
          "Google's Gemini AI service (or a backup provider, Anthropic or OpenAI) processes the content you send. "
          'Chat history older than 30 days is scheduled for deletion. '
          'Deleting Chat history clears your conversations and any older saved Chat memories. '
          'Manage the notes you approved separately in Noah’s notes. Your account, prayer journal, '
          'and data held by the AI service are unaffected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete Chat history'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _deleting) return;
    setState(() => _deleting = true);
    try {
      await api.deleteChatHistory();
      if (!mounted) return;
      ref.read(chatHistoryClearedProvider.notifier).state++;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Chat history deleted.')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(requestError(error))));
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  Future<void> _toggleContinuity(
    VoiceContinuitySettings settings,
    bool enabled,
  ) async {
    if (enabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Continue voice conversations?'),
          content: const Text(
            'When this is on, the server saves a short text excerpt of your last '
            'voice call so you can choose to continue it. Raw audio and the '
            'full transcript are not saved. Leaving it off never limits what '
            'you may talk about. You can delete the excerpt or turn this off at '
            'any time.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Not now'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Turn on'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    await settings.setEnabled(enabled);
    if (!mounted) return;
    final notice = settings.notice;
    if (notice != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(notice)));
    }
  }

  Future<void> _excludeLastVoiceCall(VoiceContinuitySettings settings) async {
    await settings.excludeLastCall();
    if (!mounted) return;
    final notice = settings.notice;
    if (notice != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(notice)));
    }
  }

  Future<void> _deleteVoiceContinuity(VoiceContinuitySettings settings) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete saved voice conversation?'),
        content: const Text(
          'This deletes the short recap the server saved and turns voice '
          'continuity off. Your current call, Chat history and Noah’s notes '
          'are not affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await settings.deleteSaved();
    if (!mounted) return;
    final notice = settings.notice;
    if (notice != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(notice)));
    }
  }

  Future<void> _pickVoice(LiveCallVoiceSettings settings) async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => _VoicePicker(selected: settings.chosen),
    );
    if (chosen != null) await settings.choose(chosen);
  }

  Widget _picker(
    String label,
    String value,
    Map<String, String> choices,
    ValueChanged<String?> changed,
  ) => DropdownMenu<String>(
    initialSelection: value,
    expandedInsets: EdgeInsets.zero,
    key: ValueKey((label, value)),
    label: Text(label),
    enabled: !_saving,
    dropdownMenuEntries: [
      for (final entry in choices.entries)
        DropdownMenuEntry(value: entry.key, label: entry.value),
    ],
    onSelected: changed,
  );

  Widget _bsbNote(BuildContext context) => Padding(
    key: const Key('bsb-translation-note'),
    padding: const EdgeInsets.only(top: 6),
    child: Text(
      'Verified Scripture citations in chat and the daily verse use the '
      'Berean Standard Bible (BSB). The Bible reader offers more translations.',
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(workerApiProvider);
    final profile = api == null ? null : ref.watch(profileDataProvider);
    final liveCall = ref.watch(liveCallEnabledProvider);
    if (profile?.isLoading == true && !profile!.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    if (profile?.hasError == true) {
      return Center(
        child: TextButton(
          onPressed: () => ref.invalidate(profileDataProvider),
          child: const Text('Could not load preferences · Retry'),
        ),
      );
    }
    final current = profile?.valueOrNull;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    return SingleChildScrollView(
      key: const Key('settings-scroll'),
      padding: const EdgeInsets.fromLTRB(
        CompanionTheme.space5,
        CompanionTheme.space4,
        CompanionTheme.space5,
        CompanionTheme.space6,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SettingsSectionTitle('Preferences'),
          Text(
            'Shape how your companion speaks to you.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: CompanionTheme.space4),
          if (liveCall) ...[
            ListenableBuilder(
              listenable: ref.watch(liveCallVoiceSettingsProvider),
              builder: (context, _) {
                final settings = ref.read(liveCallVoiceSettingsProvider);
                final chosen = liveCallVoiceById(settings.chosen);
                final applied = settings.applied;
                return _SettingsCard(
                  children: [
                    ListTile(
                      key: const Key('settings-voice'),
                      leading: const Icon(Icons.record_voice_over_outlined),
                      title: const Text('Live call voice'),
                      subtitle: Text(
                        settings.pendingServerSupport
                            ? '${chosen.id} selected. Calls use $applied until '
                                  'the voice service supports your choice.'
                            : '${chosen.id} · ${chosen.descriptor}. '
                                  'Applies from your next call.',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _pickVoice(settings),
                    ),
                    const Divider(height: 1),
                    ListenableBuilder(
                      listenable: ref.watch(liveCallHapticsSettingsProvider),
                      builder: (context, _) {
                        final haptics = ref.read(
                          liveCallHapticsSettingsProvider,
                        );
                        return SwitchListTile(
                          key: const Key('settings-live-call-haptics'),
                          secondary: const Icon(Icons.vibration_rounded),
                          title: const Text('Call haptics'),
                          subtitle: const Text(
                            'One light tick when the companion begins speaking.',
                          ),
                          value: haptics.enabled,
                          onChanged: (value) =>
                              unawaited(haptics.setEnabled(value)),
                        );
                      },
                    ),
                    if (ref.watch(liveCallTransportModeProvider) == 'server') ...[
                      const Divider(height: 1),
                      SwitchListTile(
                        key: const Key('settings-live-call-typing'),
                        secondary: const Icon(Icons.keyboard_rounded),
                        title: const Text('Type messages in Live Talk'),
                        subtitle: const Text(
                          'Use a direct session so you can type during a call. '
                          'Applies from your next call.',
                        ),
                        value: ref.watch(liveCallTypedModeProvider),
                        onChanged: (value) => ref
                            .read(liveCallTypedModeProvider.notifier)
                            .state = value,
                      ),
                    ],
                  ],
                );
              },
            ),
            const SizedBox(height: CompanionTheme.space4),
          ],
          _picker(
            'Christian tradition',
            _tradition ?? (current?['denomination'] as String?) ?? 'general',
            _traditions,
            (value) => setState(() => _tradition = value),
          ),
          const SizedBox(height: 16),
          _picker(
            'Bible translation',
            _translation ??
                (current?['preferredTranslation'] as String?) ??
                'BSB',
            const {'BSB': 'BSB', 'WEB': 'WEB', 'KJV': 'KJV'},
            (value) => setState(() => _translation = value),
          ),
          _bsbNote(context),
          if (ref.watch(bibleRepositoryProvider).isFeatureVisible) ...[
            const SizedBox(height: CompanionTheme.space3),
            FutureBuilder<int>(
              future: ref.read(bibleRepositoryProvider).totalOfflineBytes(),
              builder: (context, snap) => _SettingsCard(
                children: [
                  ListTile(
                    key: const Key('settings-bible-downloads'),
                    leading: const Icon(Icons.download_for_offline_outlined),
                    title: const Text('Bible downloads'),
                    subtitle: Text(
                      '${formatStorageMb(snap.data ?? 0)} stored offline',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const BibleDownloadsScreen(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: CompanionTheme.space4),
          _picker(
            'Reply language',
            _language ?? (current?['preferredLanguage'] as String?) ?? 'en',
            _languages,
            (value) => setState(() => _language = value),
          ),
          if (api != null) ...[
            const SizedBox(height: CompanionTheme.space4),
            PressScale(
              enabled: !_saving,
              child: FilledButton(
                onPressed: _saving ? null : () => _save(api, current),
                child: const Text('Save preferences'),
              ),
            ),
          ],
          const SizedBox(height: CompanionTheme.space6),
          const _SettingsSectionTitle(
            'Privacy',
            key: Key('settings-privacy-section'),
          ),
          if (liveCall) ...[
            ListenableBuilder(
              listenable: ref.watch(voiceContinuitySettingsProvider),
              builder: (context, _) {
                final continuity = ref.read(voiceContinuitySettingsProvider);
                final updated = continuity.offer?.updatedAt;
                return _SettingsCard(
                  children: [
                    SwitchListTile(
                      key: const Key('settings-voice-continuity'),
                      secondary: const Icon(
                        Icons.replay_circle_filled_outlined,
                      ),
                      title: const Text('Continue voice conversations'),
                      subtitle: Text(
                        updated == null
                            ? voiceContinuityConsentCopy
                            : '$voiceContinuityConsentCopy\nSaved call: ${formatTimestampSummary(updated, use24Hour: use24Hour)}',
                      ),
                      value: continuity.enabled,
                      onChanged: continuity.busy
                          ? null
                          : (value) =>
                                unawaited(_toggleContinuity(continuity, value)),
                    ),
                    if (continuity.canResume)
                      ListTile(
                        leading: const Icon(Icons.history),
                        title: const Text('Forget this saved conversation'),
                        subtitle: const Text(
                          'Do not offer the last call to continue.',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        enabled: !continuity.busy,
                        onTap: () =>
                            unawaited(_excludeLastVoiceCall(continuity)),
                      ),
                    if (continuity.enabled || continuity.offer != null)
                      ListTile(
                        key: const Key('settings-voice-continuity-delete'),
                        leading: Icon(
                          Icons.delete_outline,
                          color: colors.error,
                        ),
                        title: Text(
                          'Delete saved voice conversation',
                          style: TextStyle(color: colors.error),
                        ),
                        subtitle: const Text(
                          'Deletes the excerpt and turns this off.',
                        ),
                        enabled: !continuity.busy,
                        onTap: () =>
                            unawaited(_deleteVoiceContinuity(continuity)),
                      ),
                    if (continuity.notice case final notice?)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Text(
                          notice,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: continuity.loadFailed
                                ? colors.error
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: CompanionTheme.space4),
          ],
          _SettingsCard(
            children: [
              ListTile(
                key: const Key('settings-chat-privacy'),
                leading: const Icon(Icons.shield_outlined),
                title: const Text('Chat privacy'),
                subtitle: const Text(
                  'How messages are processed, and deleting Chat history',
                ),
                trailing: const Icon(Icons.chevron_right),
                enabled: api != null && !_deleting,
                onTap: api == null ? null : () => _chatPrivacy(api),
              ),
              if (api != null) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.edit_note_outlined),
                  title: const Text('Noah’s notes'),
                  subtitle: const Text(
                    'Review what Noah can use in future chats',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => NoahNotesScreen(api: api),
                    ),
                  ),
                ),
              ],
              if (liveCall) ...[
                const Divider(height: 1),
                const ListTile(
                  key: Key('settings-voice-privacy'),
                  leading: Icon(Icons.graphic_eq),
                  title: Text('How your voice is handled'),
                  subtitle: Text(
                    'Live Talk sends microphone audio and call messages to its '
                    'voice provider, Google Gemini Live or OpenAI where configured. '
                    'Faith With keeps no call audio recordings. Your in-call '
                    'transcript clears when you leave. We keep a daily usage '
                    'count to enforce call limits. If you turn on '
                    'voice continuity above, only a single short text excerpt of '
                    'your latest exchange is stored for up to 30 days and is '
                    'deleted immediately when you turn continuity off or delete it.',
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: CompanionTheme.space5),
          const _SettingsSectionTitle('About'),
          const _SettingsCard(
            children: [
              ListTile(
                leading: CompanionMark(size: 40, rounded: true),
                title: Text('Faith With'),
                subtitle: Text('Scripture-grounded Christian companion'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingsSectionTitle extends StatelessWidget {
  const _SettingsSectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: CompanionTheme.space2),
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: theme.textTheme.titleMedium?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: Theme.of(context).brightness == Brightness.dark
          ? colors.surfaceContainer
          : colors.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(CompanionTheme.radiusMd),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.6)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// Voice choices for Live Call. Choosing a voice and hearing it are separate:
/// Play previews one fixed line in that voice (one at a time, stopped when the
/// picker closes); "Use this voice" saves the choice for the next call.
class _VoicePicker extends ConsumerStatefulWidget {
  const _VoicePicker({required this.selected});

  final String selected;

  @override
  ConsumerState<_VoicePicker> createState() => _VoicePickerState();
}

class _VoicePickerState extends ConsumerState<_VoicePicker> {
  late String _choice = widget.selected;
  String? _playing;
  Object? _focus;
  Map<String, bool> _available = const {};
  late final VoicePreviewSource _source = ref.read(voicePreviewSourceProvider);
  late final AudioFocusCoordinator _audio = ref.read(audioFocusProvider);

  @override
  void initState() {
    super.initState();
    unawaited(_probe());
  }

  Future<void> _probe() async {
    final found = <String, bool>{
      for (final voice in liveCallVoices) voice.id: await _source.has(voice.id),
    };
    if (mounted) setState(() => _available = found);
  }

  Future<void> _stopPreview() async {
    if (_playing == null) return;
    _audio.release(_focus);
    _focus = null;
    if (mounted) setState(() => _playing = null);
    await _source.stop();
  }

  Future<void> _togglePreview(String id) async {
    if (_playing == id) return _stopPreview();
    _focus = await _audio.claim('voice-preview', () async {
      if (mounted) setState(() => _playing = null);
      await _source.stop();
    });
    if (!mounted) return;
    setState(() => _playing = id);
    try {
      await _source.play(
        id,
        onDone: () {
          if (mounted && _playing == id) setState(() => _playing = null);
          _audio.release(_focus);
        },
      );
    } catch (_) {
      if (mounted) setState(() => _playing = null);
      _audio.release(_focus);
    }
  }

  @override
  void dispose() {
    if (_playing != null) {
      _audio.release(_focus);
      unawaited(_source.stop());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final anyPreview = _available.values.any((v) => v);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
                    child: Semantics(
                      header: true,
                      child: Text(
                        'Live call voice',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                    child: Text(
                      anyPreview || _available.isEmpty
                          ? 'Play hears a short line in that voice. Your choice '
                                'applies from the next call.'
                          : 'Voice previews are not available in this build yet. '
                                'Your choice applies from the next call.',
                      key: const Key('voice-picker-note'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  RadioGroup<String>(
                    groupValue: _choice,
                    onChanged: (value) {
                      if (value != null) setState(() => _choice = value);
                    },
                    child: Column(
                      children: [
                        for (final voice in liveCallVoices)
                          RadioListTile<String>(
                            key: Key('voice-option-${voice.id}'),
                            value: voice.id,
                            title: Text(
                              voice.id == defaultLiveCallVoiceId
                                  ? '${voice.id} (default)'
                                  : voice.id,
                            ),
                            subtitle: Text(voice.descriptor),
                            secondary: _PreviewButton(
                              voice: voice,
                              available: _available[voice.id] ?? false,
                              playing: _playing == voice.id,
                              onPressed: () =>
                                  unawaited(_togglePreview(voice.id)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            child: FilledButton(
              key: const Key('voice-save'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: () {
                unawaited(_stopPreview());
                Navigator.of(context).pop(_choice);
              },
              child: Text('Use $_choice'),
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewButton extends StatelessWidget {
  const _PreviewButton({
    required this.voice,
    required this.available,
    required this.playing,
    required this.onPressed,
  });

  final LiveCallVoice voice;
  final bool available;
  final bool playing;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final description = !available
        ? '${voice.id} preview not available yet'
        : playing
        ? 'Stop ${voice.id} preview'
        : 'Play ${voice.id} preview';
    return Tooltip(
      message: description,
      child: Semantics(
        button: true,
        enabled: available,
        excludeSemantics: true,
        child: PressScale(
          enabled: available,
          child: TextButton.icon(
            key: Key('voice-preview-${voice.id}'),
            onPressed: available ? onPressed : null,
            style: TextButton.styleFrom(
              minimumSize: const Size(88, 48),
              foregroundColor: playing ? colors.primary : colors.onSurfaceVariant,
            ),
            icon: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              transitionBuilder: (child, anim) =>
                  ScaleTransition(scale: anim, child: child),
              child: Icon(
                !available
                    ? Icons.volume_off_outlined
                    : playing
                    ? Icons.stop_circle_outlined
                    : Icons.play_circle_outline,
                key: ValueKey((available, playing)),
              ),
            ),
            label: Text(!available ? 'Unavailable' : (playing ? 'Stop' : 'Play')),
          ),
        ),
      ),
    );
  }
}
