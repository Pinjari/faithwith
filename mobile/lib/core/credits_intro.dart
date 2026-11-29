import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Remembers whether the first-time credits explanation was dismissed.
///
/// Scoped per Firebase UID in the same way as the first-use notice
/// and onboarding stores. Persists a small flag file in the app
/// support directory.
abstract class CreditsIntroStore {
  Future<bool> seen();
  Future<void> markSeen();
}

/// Persists the flag as a file in the app support directory.
class FileCreditsIntroStore implements CreditsIntroStore {
  FileCreditsIntroStore({this.fileName = 'credits_intro_seen'});

  final String fileName;
  bool _seenInMemory = false;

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
  Future<bool> seen() async {
    if (_seenInMemory) return true;
    final file = await _file();
    if (file == null) return _seenInMemory;
    try {
      return file.existsSync() || _seenInMemory;
    } catch (_) {
      return _seenInMemory;
    }
  }

  @override
  Future<void> markSeen() async {
    _seenInMemory = true;
    final file = await _file();
    if (file == null) return;
    try {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      file.writeAsStringSync('seen');
    } catch (_) {
      // Acknowledgement stays in memory for this launch.
    }
  }
}

/// Test/preview implementation that never touches the filesystem.
class InMemoryCreditsIntroStore implements CreditsIntroStore {
  InMemoryCreditsIntroStore({bool seen = false}) : _seen = seen;

  bool _seen;

  @override
  Future<bool> seen() async => _seen;

  @override
  Future<void> markSeen() async => _seen = true;
}

final creditsIntroStoreProvider = Provider<CreditsIntroStore>(
  (ref) => FileCreditsIntroStore(),
  dependencies: [],
);

final creditsIntroSeenProvider = FutureProvider<bool>(
  (ref) => ref.watch(creditsIntroStoreProvider).seen(),
  dependencies: [creditsIntroStoreProvider],
);
