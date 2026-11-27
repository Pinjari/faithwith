import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../worker_api.dart';

/// A saved voice conversation the server can offer to continue.
///
/// Only server-side identifiers and a timestamp cross this boundary. The app
/// never stores the excerpt, the recent exchange, raw audio or a transcript.
@immutable
class VoiceContinuityOffer {
  const VoiceContinuityOffer({required this.id, this.updatedAt});

  final String id;
  final DateTime? updatedAt;
}

/// The server-owned half of voice continuity. The Worker stores the bounded
/// text recap, assembles the prompt, enforces retention and account isolation,
/// and returns a one-use resume id.
abstract class VoiceContinuityApi {
  Future<void> setConsent(bool enabled);
  Future<VoiceContinuityOffer?> latest();
  Future<void> deleteSaved();
  Future<void> excludeLastCall();
}

/// Consent and saved-call metadata for the Worker-backed pilot.
class WorkerVoiceContinuityApi implements VoiceContinuityApi {
  WorkerVoiceContinuityApi(this._api);

  final WorkerApi _api;

  @override
  Future<void> setConsent(bool enabled) =>
      _api.setVoiceContinuityConsent(enabled);

  @override
  Future<VoiceContinuityOffer?> latest() async {
    final json = await _api.voiceContinuityOffer();
    if (json == null || json['available'] != true) return null;
    final id = json['resumeId'];
    if (id is! String || id.isEmpty) return null;
    return VoiceContinuityOffer(
      id: id,
      updatedAt: DateTime.tryParse('${json['updatedAt'] ?? ''}'),
    );
  }

  @override
  Future<void> deleteSaved() => _api.deleteVoiceContinuity();

  @override
  Future<void> excludeLastCall() => _api.excludeLastVoiceCall();
}

/// Local consent only. The server remains the source of truth for whether a
/// recap exists; this flag never carries conversation content.
abstract class VoiceContinuityStore {
  Future<bool> readEnabled();
  Future<void> writeEnabled(bool enabled);
  Future<void> clear();
}

class FileVoiceContinuityStore implements VoiceContinuityStore {
  FileVoiceContinuityStore({this.fileName = 'voice_continuity_consent'});

  final String fileName;

  Future<File?> _file() async {
    try {
      final directory = await getApplicationSupportDirectory().timeout(
        const Duration(seconds: 2),
      );
      if (!directory.existsSync()) directory.createSync(recursive: true);
      return File('${directory.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> readEnabled() async {
    final file = await _file();
    if (file == null || !file.existsSync()) return false;
    try {
      return file.readAsStringSync().trim() == '1';
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> writeEnabled(bool enabled) async {
    final file = await _file();
    if (file == null) return;
    try {
      file.writeAsStringSync(enabled ? '1' : '0');
    } catch (_) {
      // The choice still applies for this launch.
    }
  }

  @override
  Future<void> clear() async {
    final file = await _file();
    if (file == null) return;
    try {
      if (file.existsSync()) file.deleteSync();
    } catch (_) {
      // Nothing else to do; the server copy is deleted separately.
    }
  }
}

class InMemoryVoiceContinuityStore implements VoiceContinuityStore {
  InMemoryVoiceContinuityStore({this.enabled = false});

  bool enabled;

  @override
  Future<bool> readEnabled() async => enabled;

  @override
  Future<void> writeEnabled(bool value) async => enabled = value;

  @override
  Future<void> clear() async => enabled = false;
}

const voiceContinuityConsentCopy =
    'Off by default. When on, the server keeps a short text excerpt of your last '
    'voice call so you can continue it next time. The excerpt is not shown in '
    'Chat or Noah’s notes, and raw audio is never saved. Faith questions, '
    'admissions and sensitive disclosures are still welcome either way.';

/// Consent, deletion and the last saved call. Disabling removes the saved
/// recap on the server as well as the local choice.
class VoiceContinuitySettings extends ChangeNotifier {
  VoiceContinuitySettings(this._store, {VoiceContinuityApi? api}) : _api = api;

  final VoiceContinuityStore _store;
  VoiceContinuityApi? _api;

  bool _enabled = false;
  bool _loaded = false;
  bool _busy = false;
  String? _notice;
  bool _loadFailed = false;
  VoiceContinuityOffer? _offer;

  bool get enabled => _enabled;
  bool get loaded => _loaded;
  bool get busy => _busy;
  String? get notice => _notice;
  bool get loadFailed => _loadFailed;
  VoiceContinuityOffer? get offer => _offer;

  /// A short, explicit choice is available before a fresh call starts.
  bool get canResume => _enabled && _offer != null && !_busy;

  /// The API is attached late because the signed-in Worker client is created
  /// outside this provider in corrected builds, and tests inject a fake.
  set api(VoiceContinuityApi? value) {
    _api = value;
    if (_enabled && value != null) unawaited(refreshOffer());
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    _enabled = await _store.readEnabled();
    notifyListeners();
    if (_enabled) await refreshOffer();
  }

  Future<bool> setEnabled(bool enabled) async {
    if (_busy || enabled == _enabled) return _enabled;
    _busy = true;
    _notice = null;
    _loadFailed = false;
    notifyListeners();
    try {
      if (enabled) {
        // Consent is stored by the server first. If it is unavailable, the
        // preference stays off rather than pretending a recap is protected.
        final api = _api;
        if (api != null) await api.setConsent(true);
        _enabled = true;
        await _store.writeEnabled(true);
        _notice = 'Voice continuity is on. This call can be continued later.';
        if (api != null) await _refreshOfferLocked();
      } else {
        _enabled = false;
        _offer = null;
        await _store.writeEnabled(false);
        try {
          await _api?.deleteSaved();
        } catch (_) {
          // The local opt-out still stands; the screen says the server copy
          // could not be confirmed deleted so it is never implied.
          _notice =
              'Voice continuity is off here. The saved recap could not be '
              'confirmed deleted. Try again when you are online.';
          _loadFailed = true;
        }
        if (_notice == null) {
          _notice =
              'Voice continuity is off and the saved excerpt was deleted.';
        }
      }
    } catch (_) {
      _enabled = false;
      _notice =
          'Voice continuity is not available yet. Nothing was saved or '
          'resumed.';
      _loadFailed = true;
      try {
        await _store.writeEnabled(false);
      } catch (_) {}
    } finally {
      _busy = false;
      notifyListeners();
    }
    return _enabled;
  }

  Future<void> refreshOffer() async {
    if (!_enabled || _busy) return;
    _busy = true;
    _loadFailed = false;
    notifyListeners();
    try {
      await _refreshOfferLocked();
    } catch (_) {
      _offer = null;
      _loadFailed = true;
      _notice =
          'Could not check for a saved voice conversation. You can start a '
          'new call.';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _refreshOfferLocked() async {
    _offer = await _api?.latest();
  }

  /// Keep a sensitive call out of the resumable recap without turning
  /// continuity off for later calls.
  Future<void> excludeLastCall() async {
    if (_busy) return;
    _busy = true;
    _notice = null;
    notifyListeners();
    try {
      await _api?.excludeLastCall();
      _offer = null;
      _notice = 'This call will not be offered to continue.';
    } catch (_) {
      _loadFailed = true;
      _notice = 'Could not update that call. Try again when you are online.';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Explicit deletion from Settings, independent of the switch.
  Future<void> deleteSaved() async {
    if (_busy) return;
    _busy = true;
    _notice = null;
    _loadFailed = false;
    notifyListeners();
    try {
      await _api?.deleteSaved();
      _offer = null;
      _enabled = false;
      await _store.writeEnabled(false);
      await _store.clear();
      _notice = 'Saved voice conversation deleted. Voice continuity is off.';
    } catch (_) {
      _loadFailed = true;
      _notice =
          'The saved voice conversation could not be deleted. Try again when '
          'you are online.';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }
}

/// One-use resume id for the session about to start. Null means a fresh call
/// with no prior voice context. The transport reads this once when it creates
/// the server session, so an offer can never leak into a later fresh call.
final liveCallResumeIdProvider = StateProvider<String?>(
  (ref) => null,
  dependencies: [],
);

/// Tests and the offline preview use an in-memory store (off by default, no
/// platform channel); the signed-in app overrides this in `auth_gate.dart`
/// with a file scoped to the account.
final voiceContinuityStoreProvider = Provider<VoiceContinuityStore>(
  (ref) => InMemoryVoiceContinuityStore(),
  dependencies: [],
);

final voiceContinuitySettingsProvider =
    ChangeNotifierProvider<VoiceContinuitySettings>((ref) {
      final api = ref.watch(workerApiProvider);
      final settings = VoiceContinuitySettings(
        ref.watch(voiceContinuityStoreProvider),
        api: api == null ? null : WorkerVoiceContinuityApi(api),
      );
      unawaited(settings.load());
      return settings;
    }, dependencies: [voiceContinuityStoreProvider, workerApiProvider]);
