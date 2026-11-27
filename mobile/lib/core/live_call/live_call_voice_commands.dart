/// Spoken call controls recognized on the device.
///
/// Only a *standalone* utterance counts: the whole thing the person said must
/// be the command (allowing a polite word or two around it). "Stop" inside a
/// sentence such as "how do I stop worrying" is an ordinary question and is
/// never treated as a control. No text is logged or sent anywhere by this
/// classifier; the provider already heard the words as audio.
enum LiveCallVoiceCommand { none, stop, resume }

const _stopPhrases = <String>{
  'stop',
  'stop it',
  'stop now',
  'stop please',
  'please stop',
  'stop talking',
  'stop there',
  'okay stop',
  'ok stop',
  'pause',
  'pause please',
  'please pause',
  // Not bare "wait": it usually starts a question ("Wait, what did Paul
  // mean?") and the first fragment alone must not pause the call.
  'hold on',
  'wait stop',
  'hang on',
};

const _resumePhrases = <String>{
  'continue',
  'continue please',
  'please continue',
  'okay continue',
  'ok continue',
  'go on',
  'go on please',
  'please go on',
  'keep going',
  'carry on',
  'resume',
  'please resume',
  'go ahead',
};

/// Classifies one finished utterance. Repeated words ("stop stop") count as
/// the command too, because a person who repeats it means it.
LiveCallVoiceCommand classifyLiveCallCommand(String transcript) {
  final normalized = transcript
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z' ]+"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (normalized.isEmpty) return LiveCallVoiceCommand.none;
  // Collapse an exact repeat ("stop stop", "continue continue").
  final words = normalized.split(' ');
  final deduped = <String>[];
  for (final word in words) {
    if (deduped.isEmpty || deduped.last != word) deduped.add(word);
  }
  final phrase = deduped.join(' ');
  if (deduped.length > 4) return LiveCallVoiceCommand.none;
  if (_stopPhrases.contains(phrase)) return LiveCallVoiceCommand.stop;
  if (_resumePhrases.contains(phrase)) return LiveCallVoiceCommand.resume;
  return LiveCallVoiceCommand.none;
}

/// True when [transcript] could still grow into a command. Used to decide
/// whether a short, not yet transcribed utterance should briefly hold a reply.
bool mayBecomeLiveCallCommand(String transcript) =>
    transcript.trim().isEmpty ||
    classifyLiveCallCommand(transcript) != LiveCallVoiceCommand.none;
