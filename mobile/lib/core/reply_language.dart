import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'worker_api.dart';

const supportedReplyLanguages = <String, String>{
  'en': 'English',
  'es': 'Español',
  'pt': 'Português',
  'fr': 'Français',
  'tl': 'Tagalog',
  'hi': 'हिन्दी',
};

/// BCP-47 locale tag matching an app reply language code for platform TTS/ASR.
String ttsLocaleForLanguage(String? language) => switch (language?.toLowerCase()) {
  'es' => 'es-ES',
  'pt' => 'pt-BR',
  'fr' => 'fr-FR',
  'hi' => 'hi-IN',
  'tl' || 'fil' => 'fil-PH',
  _ => 'en-US',
};

final selectedReplyLanguageProvider = StateProvider<String?>(
  (ref) => null,
  dependencies: const [],
);

final profileDataProvider = FutureProvider<Json?>((ref) async {
  final api = ref.watch(workerApiProvider);
  return api == null ? null : api.profile();
}, dependencies: [workerApiProvider]);

final replyLanguageProvider = Provider<String>((ref) {
  return ref.watch(selectedReplyLanguageProvider) ??
      (ref.watch(profileDataProvider).valueOrNull?['preferredLanguage']
          as String?) ??
      'en';
}, dependencies: [profileDataProvider, selectedReplyLanguageProvider]);
