import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// One Gemini Live prebuilt voice offered in Settings. Ids are the provider's
/// voice names; descriptors are Google's own one-word labels.
@immutable
class LiveCallVoice {
  const LiveCallVoice(this.id, this.descriptor);

  final String id;
  final String descriptor;
}

/// The default the Worker pins today.
const defaultLiveCallVoiceId = 'Sulafat';

/// Voices offered in Settings: calm, conversational choices. The Worker must
/// accept exactly these ids (see the hand-off contract).
const liveCallVoices = <LiveCallVoice>[
  LiveCallVoice('Sulafat', 'Warm'),
  LiveCallVoice('Achernar', 'Soft'),
  LiveCallVoice('Vindemiatrix', 'Gentle'),
  LiveCallVoice('Callirrhoe', 'Easy-going'),
  LiveCallVoice('Aoede', 'Breezy'),
  LiveCallVoice('Charon', 'Informative'),
];

LiveCallVoice liveCallVoiceById(String? id) => liveCallVoices.firstWhere(
  (voice) => voice.id == id,
  orElse: () => liveCallVoices.first,
);

/// Where the choice is remembered. File-backed in the app, in memory in tests.
abstract class LiveCallVoiceStore {
  Future<({String? chosen, String? applied})> read();
  Future<void> write({required String chosen, String? applied});
}

class FileLiveCallVoiceStore implements LiveCallVoiceStore {
  FileLiveCallVoiceStore({this.fileName = 'live_call_voice'});

  final String fileName;

  Future<File?> _file() async {
    try {
      final directory = await getApplicationSupportDirectory();
      if (!directory.existsSync()) directory.createSync(recursive: true);
      return File('${directory.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<({String? chosen, String? applied})> read() async {
    final file = await _file();
    if (file == null || !file.existsSync())
      return (chosen: null, applied: null);
    try {
      final parts = file.readAsStringSync().trim().split('|');
      String? valid(String? id) =>
          liveCallVoices.any((v) => v.id == id) ? id : null;
      return (
        chosen: valid(parts.isNotEmpty ? parts[0] : null),
        applied: valid(parts.length > 1 ? parts[1] : null),
      );
    } catch (_) {
      return (chosen: null, applied: null);
    }
  }

  @override
  Future<void> write({required String chosen, String? applied}) async {
    final file = await _file();
    if (file == null) return;
    try {
      file.writeAsStringSync('$chosen|${applied ?? ''}');
    } catch (_) {
      // The choice still applies for this launch.
    }
  }
}

class InMemoryLiveCallVoiceStore implements LiveCallVoiceStore {
  String? chosen;
  String? applied;

  @override
  Future<({String? chosen, String? applied})> read() async =>
      (chosen: chosen, applied: applied);

  @override
  Future<void> write({required String chosen, String? applied}) async {
    this.chosen = chosen;
    this.applied = applied;
  }
}

/// The person's voice choice and the voice the server actually applied on
/// the last call. The choice takes effect on the next call. The server is the
/// authority: when it does not confirm a voice, calls use its default.
class LiveCallVoiceSettings extends ChangeNotifier {
  LiveCallVoiceSettings(this._store);

  final LiveCallVoiceStore _store;
  String _chosen = defaultLiveCallVoiceId;
  String? _applied;
  bool _loaded = false;

  String get chosen => _chosen;

  /// Voice the last call actually used, as reported by the server; null until
  /// a call has connected.
  String? get applied => _applied;

  /// The chosen voice is not what the server applies (yet).
  bool get pendingServerSupport => _applied != null && _applied != _chosen;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final saved = await _store.read();
    _chosen = saved.chosen ?? _chosen;
    _applied = saved.applied;
    notifyListeners();
  }

  Future<void> choose(String id) async {
    if (!liveCallVoices.any((v) => v.id == id) || id == _chosen) return;
    _chosen = id;
    notifyListeners();
    await _store.write(chosen: _chosen, applied: _applied);
  }

  /// Called after a session is provisioned with what the server applied.
  Future<void> recordApplied(String id) async {
    if (_applied == id) return;
    _applied = id;
    notifyListeners();
    await _store.write(chosen: _chosen, applied: _applied);
  }
}

final liveCallVoiceStoreProvider = Provider<LiveCallVoiceStore>(
  (ref) => FileLiveCallVoiceStore(),
);

final liveCallVoiceSettingsProvider =
    ChangeNotifierProvider<LiveCallVoiceSettings>((ref) {
      final settings = LiveCallVoiceSettings(
        ref.watch(liveCallVoiceStoreProvider),
      );
      unawaited(settings.load());
      return settings;
    }, dependencies: [liveCallVoiceStoreProvider]);
