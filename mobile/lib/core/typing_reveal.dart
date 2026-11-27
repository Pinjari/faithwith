import 'dart:math' as math;

/// Returns the character length of [text] at [targetChars] snapped cleanly to a
/// word boundary so words appear whole without mid-word wrapping jumps.
///
/// Falls back to surrogate-safe character slicing for scripts without spaces.
int revealWordBoundaryLength(String text, int targetChars) {
  if (text.isEmpty || targetChars <= 0) return 0;
  if (targetChars >= text.length) return text.length;

  var safeTarget = targetChars;
  // Avoid splitting a UTF-16 surrogate pair when falling back to char slicing.
  if (safeTarget > 0 && safeTarget < text.length) {
    final prev = text.codeUnitAt(safeTarget - 1);
    final curr = text.codeUnitAt(safeTarget);
    if (prev >= 0xD800 && prev <= 0xDBFF && curr >= 0xDC00 && curr <= 0xDFFF) {
      safeTarget++;
    }
  }

  final words = RegExp(r'\S+\s*').allMatches(text);
  var longestWord = 0;
  var snapped = 0;
  for (final match in words) {
    final wordOnlyEnd = text.substring(match.start, match.end).trimRight().length + match.start;
    longestWord = math.max(longestWord, wordOnlyEnd - match.start);
    if (longestWord > 24) {
      // Unspaced text (e.g. CJK or a long URL): slice at surrogate-safe target.
      return safeTarget.clamp(0, text.length);
    }
    if (safeTarget > match.start) {
      // Once progress enters a word, reveal the whole word cleanly; wait for
      // the next word's start before revealing it.
      snapped = safeTarget >= match.end ? match.end : wordOnlyEnd;
    } else {
      break;
    }
  }
  return snapped == 0 ? safeTarget : snapped.clamp(0, text.length);
}

/// Returns the prefix of [text] visible at [fraction] (0.0 to 1.0) on a clean
/// word boundary.
String revealTextAtFraction(String text, double fraction) {
  if (text.isEmpty || fraction <= 0) return '';
  if (fraction >= 1) return text;
  final target = (text.length * fraction).ceil();
  final end = revealWordBoundaryLength(text, target);
  return text.substring(0, end);
}

double _charSpeechWeight(int codeUnit) {
  if (codeUnit == 0x20 || codeUnit == 0x09) return 0.35;
  if (codeUnit == 0x0A || codeUnit == 0x2E || codeUnit == 0x21 || codeUnit == 0x3F) {
    return 6.0;
  }
  if (codeUnit == 0x2C || codeUnit == 0x3B || codeUnit == 0x3A) return 3.5;
  return 1.0;
}

/// Estimates spoken pacing weight for [text], accounting for clause and
/// sentence pauses (commas, periods, question/exclamation marks).
double spokenTextWeight(String text) {
  var total = 0.0;
  for (var i = 0; i < text.length; i++) {
    total += _charSpeechWeight(text.codeUnitAt(i));
  }
  return total;
}

/// Maps audio playback [fraction] (0.0 to 1.0) to a word-aligned prefix length
/// of [text], accounting for punctuation pauses and an optional spoken
/// [leadText] (such as a spoken citation prefix ahead of the displayed caption).
///
/// When [leadDisplayLength] is > 0, the leading `[0, leadDisplayLength)`
/// characters of [text] (e.g., `"Philippians 4:6-7 (BSB). "`) are revealed
/// during [leadText]'s spoken window, and the remaining body is revealed after.
int revealSpokenWordLength(
  String text,
  double fraction, {
  String? leadText,
  int leadDisplayLength = 0,
}) {
  if (text.isEmpty || fraction <= 0) return 0;
  if (fraction >= 1) return text.length;

  final hasLead = leadText != null && leadText.isNotEmpty;
  final displayPrefixLen = leadDisplayLength.clamp(0, text.length);
  final leadWeight = hasLead ? spokenTextWeight(leadText) : 0.0;
  final bodyText = displayPrefixLen > 0 ? text.substring(displayPrefixLen) : text;
  final bodyWeight = spokenTextWeight(bodyText);
  final totalWeight = leadWeight + bodyWeight;
  if (totalWeight <= 0) {
    return revealWordBoundaryLength(text, (text.length * fraction).ceil());
  }

  final elapsedWeight = totalWeight * fraction;
  if (hasLead && elapsedWeight <= leadWeight) {
    if (displayPrefixLen == 0) return 0;
    final leadFrac = (elapsedWeight / leadWeight).clamp(0.0, 1.0);
    return revealSpokenWordLength(text.substring(0, displayPrefixLen), leadFrac);
  }

  final bodyTargetWeight = elapsedWeight - leadWeight;
  if (bodyTargetWeight >= bodyWeight) return text.length;

  var accum = 0.0;
  var rawIndex = 0;
  for (var i = 0; i < bodyText.length; i++) {
    accum += _charSpeechWeight(bodyText.codeUnitAt(i));
    rawIndex = i + 1;
    if (accum >= bodyTargetWeight) break;
  }
  return displayPrefixLen + revealWordBoundaryLength(bodyText, rawIndex);
}
