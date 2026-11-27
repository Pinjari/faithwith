/// Local safety gates for the Live Call prototype.
///
/// A live call has no server in the reply path, so two things that the text
/// chat enforces server-side have to happen here:
///
/// 1. **Crisis screening of the input transcript.** Pilot matches stop the
///    call and show local guidance without submitting the transcript to Chat.
/// 2. **A post-hoc spoken-output check.** Audio is already playing when the
///    output transcript arrives, so this cannot prevent the first sentence from
///    being heard. It stops playback as soon as a violation appears and ends the
///    call. This limit is documented as a release blocker in
///    `docs/10_LIVE_CALL_PROTOTYPE.md`.
library;

/// Returns authoritative crisis guidance for a transcript, or null when it
/// could not be obtained.
typedef LiveCallCrisisLookup = Future<String?> Function(String transcript);

class LiveCallSafety {
  LiveCallSafety({this.crisisLookup});

  final LiveCallCrisisLookup? crisisLookup;

  /// Guidance shown immediately when the pilot stops a call.
  static const fallbackGuidance =
      'I’m glad you told me. Your life matters. If you are in immediate danger, '
      'contact local emergency services now if you can do so safely. If you can, '
      'reach out to someone safe who can be with you. A local crisis helpline '
      'can also support you right now.';

  static final _crisis = RegExp(
    r"suicid(?:e|al)|self[- ]harm|kill myself|hurt myself|end my life|"
    r"want to die|don[’']?t want to live|domestic (?:abuse|violence)|"
    r"(?:partner|husband|wife|dad|mom) (?:hits?|beats?|is hurting|is abusing) me",
    caseSensitive: false,
  );

  /// Divine impersonation, mirroring the English part of the Worker's
  /// `unsafeVoice` guard.
  static final _impersonation = RegExp(
    r"\b(?:i am (?:the (?:lord your god|holy spirit)|jesus(?: christ)?|"
    r"god(?: almighty)?)|(?:god|jesus|the holy spirit) (?:told|commanded) me "
    r"to tell you|i (?:absolve|forgive) you (?:of|for) your sins)\b",
    caseSensitive: false,
  );

  /// A spoken chapter-and-verse citation. The text chat rejects these because
  /// only the local BSB index may supply Scripture; a voice reply cannot.
  static final _citation = RegExp(
    r"\b(?:[1-3]\s+)?(?:genesis|exodus|leviticus|numbers|deuteronomy|joshua|"
    r"judges|ruth|samuel|kings|chronicles|ezra|nehemiah|esther|job|psalms?|"
    r"proverbs|ecclesiastes|isaiah|jeremiah|lamentations|ezekiel|daniel|hosea|"
    r"joel|amos|obadiah|jonah|micah|nahum|habakkuk|zephaniah|haggai|zechariah|"
    r"malachi|matthew|mark|luke|john|acts|romans|corinthians|galatians|"
    r"ephesians|philippians|colossians|thessalonians|timothy|titus|philemon|"
    r"hebrews|james|peter|jude|revelation)\s+\d{1,3}\s*[:.]\s*\d{1,3}\b",
    caseSensitive: false,
  );

  /// True when the input needs the crisis card instead of a companion reply.
  bool isCrisis(String text) => _crisis.hasMatch(text);

  /// True when the spoken text must not continue: impersonation or a citation.
  bool isUnsafeSpokenText(String text) =>
      _impersonation.hasMatch(text) || _citation.hasMatch(text);

  /// The Worker's own crisis guidance, when it can be reached.
  Future<String?> guidanceFor(String transcript) async {
    final lookup = crisisLookup;
    if (lookup == null) return null;
    try {
      return await lookup(transcript);
    } catch (_) {
      return null;
    }
  }
}
