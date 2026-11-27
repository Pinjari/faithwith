// Caption assembly for Live Call user transcription.
//
// Gemini Live sends two different shapes of user transcript on the same
// socket:
//
// * `interimInputTranscription.text` is a *cumulative snapshot* of the
//   segment the person is still speaking. It replaces the previous
//   snapshot instead of extending it.
// * `inputTranscription.text` is a *delta* for the finalized segment. Several
//   finals can arrive for one logical utterance when the manual activity
//   detector closes and reopens a window around a natural pause.
//
// Treating both as plain appends duplicated words, dropped words when a
// snapshot was merged, and broke scripts that do not use spaces. This
// assembler keeps the two shapes apart and builds one readable string.
import 'dart:math' as math;

/// How one transcript event related to the words already on screen.
enum CaptionChunkKind { delta, snapshot, correction, repeat, stale }

/// Builds one caption from the ordered user-transcription events of a single
/// logical utterance.
class LiveCallCaptionAssembler {
  String _committed = '';
  String _segment = '';
  String _interim = '';
  String _staleSource = '';
  // Whether the previous final ended in whitespace. Some providers put the
  // word break on the trailing edge of a delta instead of the next leading one.
  bool _lastDeltaEndedSpace = false;
  bool _accepting = true;
  int _chunks = 0;
  final Map<CaptionChunkKind, int> _counts = <CaptionChunkKind, int>{
    for (final kind in CaptionChunkKind.values) kind: 0,
  };

  /// The single line to show. Never contains the same words twice.
  String get text => _compose();

  /// False after an interruption or disconnect until the next utterance
  /// begins: late words from the cut-off utterance must not join the new one.
  bool get accepting => _accepting;
  bool get isEmpty => text.trim().isEmpty;
  int get chunkCount => _chunks;
  int count(CaptionChunkKind kind) => _counts[kind] ?? 0;

  /// Starts a fresh utterance. [staleSource] is the caption of the utterance
  /// that was just interrupted, kept only to reject its late corrections.
  void beginUtterance({String? staleSource}) {
    reset();
    _staleSource = (staleSource ?? '').trim();
  }

  /// Stops accepting words for the utterance that was cut off while keeping
  /// its text available for the stale-correction guard.
  void markInterrupted() {
    final current = text.trim();
    if (current.isNotEmpty) _staleSource = current;
    _accepting = false;
  }

  /// A reconnect has no utterance identity, so hold words until the next
  /// confirmed start rather than attaching them to the old caption.
  void markDisconnected() {
    _accepting = false;
  }

  /// Re-opens an already shown line for a late correction of the same
  /// utterance. [base] is the text that line already displays.
  void seed(String base) {
    _lastDeltaEndedSpace = false;
    _committed = base.trim();
    _segment = '';
    _interim = '';
    _staleSource = '';
    _accepting = true;
  }

  void reset() {
    _lastDeltaEndedSpace = false;
    _committed = '';
    _segment = '';
    _interim = '';
    _staleSource = '';
    _accepting = true;
    _chunks = 0;
  }

  /// A cumulative snapshot of the segment currently being spoken.
  CaptionChunkKind addInterim(String raw) {
    final incoming = raw.trim();
    if (incoming.isEmpty) return _bump(CaptionChunkKind.repeat);
    if (!_accepting) return _bump(CaptionChunkKind.stale);
    _chunks++;
    if (_fromPreviousUtterance(incoming)) {
      return _bump(CaptionChunkKind.stale);
    }
    if (_segment.isNotEmpty) {
      // The provider already finalized the previous segment; the snapshot
      // belongs to the next one.
      _committed = _join(_committed, _segment);
      _segment = '';
    }
    final previous = _interim;
    final before = _canon(previous);
    final after = _canon(incoming);
    if (before == after) return _bump(CaptionChunkKind.repeat);
    // An older snapshot must not erase words that are already readable.
    if (before.isNotEmpty &&
        before.startsWith(after) &&
        before.length > after.length) {
      return _bump(CaptionChunkKind.repeat);
    }
    _interim = incoming;
    final grew = before.isEmpty || after.startsWith(before);
    return _bump(
      grew ? CaptionChunkKind.snapshot : CaptionChunkKind.correction,
    );
  }

  /// A finalized segment. Repeats and overlapping re-sends are folded in;
  /// [finished] closes the segment so a later window appends a new one.
  CaptionChunkKind addFinal(
    String raw, {
    bool finished = false,
    bool separated = false,
  }) {
    // A final is a delta, often only a few characters ("He", "llo"). Its
    // whitespace is the provider's word boundary. Trimming it away and adding a
    // space at every seam split words on screen ("He llo"). Some providers put
    // the space at the end of the previous delta instead of the start of this
    // one, so remember both edges.
    final leadSpace = raw.isNotEmpty && _isWhitespace(raw.codeUnitAt(0));
    final trailSpace =
        raw.isNotEmpty && _isWhitespace(raw.codeUnitAt(raw.length - 1));
    final seamSeparated = separated || leadSpace || _lastDeltaEndedSpace;
    final incoming = raw.trim();
    if (incoming.isEmpty) {
      if (trailSpace) _lastDeltaEndedSpace = true;
      if (finished) _commitSegment();
      return _bump(CaptionChunkKind.repeat);
    }
    if (!_accepting) return _bump(CaptionChunkKind.stale);
    _chunks++;
    if (_fromPreviousUtterance(incoming)) {
      return _bump(CaptionChunkKind.stale);
    }
    final kind = _mergeFinal(
      incoming,
      separated: seamSeparated,
      explicitBoundary: leadSpace || _lastDeltaEndedSpace,
    );
    _lastDeltaEndedSpace = trailSpace;
    if (finished) _commitSegment();
    return _bump(kind);
  }

  CaptionChunkKind _mergeFinal(
    String incoming, {
    required bool separated,
    bool explicitBoundary = false,
  }) {
    final after = _canon(incoming);
    final singleWordDelta =
        explicitBoundary && !RegExp(r'\s').hasMatch(incoming);
    if (_segment.isNotEmpty) {
      final before = _canon(_segment);
      if (after == before && !singleWordDelta) return CaptionChunkKind.repeat;
      if (!singleWordDelta && after.startsWith(before)) {
        _segment = incoming;
        _interim = '';
        return CaptionChunkKind.snapshot;
      }
      if (!singleWordDelta &&
          before.startsWith(after) &&
          _onlyPunctuation(before.substring(after.length))) {
        // A re-send without the punctuation already shown: keep the readable
        // version instead of dropping the comma or full stop.
        return CaptionChunkKind.repeat;
      }
      if (!singleWordDelta &&
          (before.startsWith(after) ||
              _commonWordPrefix(_segment, incoming) >= 2)) {
        // A final correction is authoritative, even when it is shorter.
        _segment = incoming;
        _interim = '';
        return CaptionChunkKind.correction;
      }
      _segment = _appendText(
        _segment,
        incoming,
        separated: separated,
        allowWordRepeat: singleWordDelta,
      );
      _interim = '';
      return CaptionChunkKind.delta;
    }
    if (_interim.isNotEmpty) {
      // The first final supersedes the speculative snapshot for this segment.
      final previous = _canon(_interim);
      _segment = incoming;
      _interim = '';
      if (after == previous) return CaptionChunkKind.repeat;
      if (after.startsWith(previous)) return CaptionChunkKind.snapshot;
      return CaptionChunkKind.correction;
    }
    if (_committed.isNotEmpty) {
      final base = _canon(_committed);
      if (after == base) return CaptionChunkKind.repeat;
      if (after.startsWith(base)) {
        // SMART mode sends an accumulated transcript; replace it.
        _committed = incoming;
        return CaptionChunkKind.snapshot;
      }
      if (base.startsWith(after)) {
        // An older, shorter snapshot of words already committed.
        return CaptionChunkKind.repeat;
      }
      if (_commonWordPrefix(_committed, incoming) >= 2 &&
          after.length * 2 >= base.length) {
        _committed = incoming;
        return CaptionChunkKind.correction;
      }
    }
    _segment = incoming;
    return CaptionChunkKind.delta;
  }

  void _commitSegment() {
    if (_segment.isEmpty) {
      _interim = '';
      return;
    }
    _committed = _join(_committed, _segment);
    _segment = '';
    _interim = '';
  }

  String _compose() {
    var out = _committed;
    if (_segment.isNotEmpty) {
      out = _join(out, _segment);
    } else if (_interim.isNotEmpty) {
      out = _join(out, _interim);
    }
    return out;
  }

  CaptionChunkKind _bump(CaptionChunkKind kind) {
    _counts[kind] = (_counts[kind] ?? 0) + 1;
    return kind;
  }

  /// True only when the opening chunk of a new utterance matches the entire
  /// interrupted utterance (ignoring punctuation/case). Never rejects a shorter
  /// prefix delta (which drops opening words when two requests share a phrase)
  /// or an utterance that continues past the old text.
  bool _fromPreviousUtterance(String incoming) {
    if (_staleSource.isEmpty || _chunks > 1) return false;
    final a = _canonNoPunct(incoming);
    final s = _canonNoPunct(_staleSource);
    if (a.isEmpty || s.isEmpty) return false;
    return a == s;
  }

  static String _canonNoPunct(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[\p{P}\p{S}]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Appends a delta, folding an overlap at the seam so a provider that
  /// re-sends the tail of the previous chunk does not repeat words.
  static String _appendText(
    String left,
    String right, {
    bool separated = false,
    bool allowWordRepeat = false,
  }) {
    final l = left.trimRight();
    final r = right.trimLeft();
    if (l.isEmpty) return r;
    if (r.isEmpty) return l;
    final lc = _canon(l);
    final rc = _canon(r);
    if (!allowWordRepeat) {
      if (lc == rc) return l;
      if (lc.endsWith(rc)) return l;
      final lw = l.split(RegExp(r'\s+'));
      final rw = r.split(RegExp(r'\s+'));
      final max = math.min(math.min(lw.length, rw.length), 8);
      for (var k = max; k >= 1; k--) {
        var same = true;
        for (var i = 0; i < k; i++) {
          if (_wordKey(lw[lw.length - k + i]) != _wordKey(rw[i])) {
            same = false;
            break;
          }
        }
        if (same) {
          // Keep punctuation that was attached to the overlapping right word:
          // "my shepherd, I ..." must not lose the comma it corrected in.
          final tail = rw[k - 1];
          var base = l;
          final extra = RegExp(
            r'([^\p{L}\p{N}]+)$',
            unicode: true,
          ).firstMatch(tail)?.group(1);
          if (extra != null &&
              extra.isNotEmpty &&
              _isClosingPunctuation(extra.codeUnitAt(0))) {
            base = '$l$extra';
          }
          return _join(base, rw.sublist(k).join(' '));
        }
      }
    }
    // Scripts without spaces can only be stitched by character.
    if (_noSpace(l.codeUnitAt(l.length - 1)) || _noSpace(r.codeUnitAt(0))) {
      final maxC = math.min(math.min(l.length, r.length), 12);
      for (var k = maxC; k >= 2; k--) {
        if (l.substring(l.length - k) == r.substring(0, k)) {
          return _join(l, r.substring(k));
        }
      }
    }
    if (!separated) {
      // The provider did not open a new word: this delta continues the last
      // one character for character. Only a completed sentence or clause
      // still needs its separating space.
      if (_needsSpaceAfterPunctuation(l, r)) return _join(l, r);
      return '$l$r';
    }
    return _join(l, r);
  }

  static bool _isWhitespace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

  static bool _needsSpaceAfterPunctuation(String left, String right) {
    if (left.isEmpty || right.isEmpty) return false;
    final lc = left.codeUnitAt(left.length - 1);
    final rc = right.codeUnitAt(0);
    if (_isClosingPunctuation(rc) || _isOpeningPunctuation(lc)) return false;
    if (_noSpace(lc) && _noSpace(rc)) return false;
    final sentenceEnd = lc == 0x2E || lc == 0x21 || lc == 0x3F;
    final clauseEnd = lc == 0x2C || lc == 0x3B || lc == 0x3A;
    if ((sentenceEnd || clauseEnd) && !_isWhitespace(rc)) return true;
    return false;
  }

  static String _join(String left, String right) {
    if (left.isEmpty) return right;
    if (right.isEmpty) return left;
    final lc = left.codeUnitAt(left.length - 1);
    final rc = right.codeUnitAt(0);
    return _needsSpace(lc, rc) ? '$left $right' : '$left$right';
  }

  static bool _needsSpace(int left, int right) {
    if (_isClosingPunctuation(right)) return false;
    if (_isOpeningPunctuation(left)) return false;
    if (_noSpace(left) && _noSpace(right)) return false;
    if (_isCombining(right)) return false;
    return true;
  }

  static int _commonWordPrefix(String a, String b) {
    final aw = a.split(RegExp(r'\s+'));
    final bw = b.split(RegExp(r'\s+'));
    final max = math.min(aw.length, bw.length);
    var n = 0;
    while (n < max && _wordKey(aw[n]) == _wordKey(bw[n])) {
      n++;
    }
    return n;
  }

  static String _wordKey(String word) => word.toLowerCase().replaceAll(
    RegExp(
      r'^[^a-z0-9\u00C0-\u024F\u4E00-\u9FFF]+|[^a-z0-9\u00C0-\u024F\u4E00-\u9FFF]+$',
      unicode: true,
    ),
    '',
  );

  static String _canon(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  static bool _onlyPunctuation(String text) =>
      text.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '').isEmpty;

  static bool _isClosingPunctuation(int c) =>
      c == 0x2C || // ,
      c == 0x2E || // .
      c == 0x3B || // ;
      c == 0x3A || // :
      c == 0x21 || // !
      c == 0x3F || // ?
      c == 0x29 || // )
      c == 0x5D || // ]
      c == 0x7D || // }
      c == 0x25 || // %
      c == 0xBB || // »
      c == 0x2026 || // …
      (c >= 0x3001 && c <= 0x3002) || // 、。
      (c >= 0xFF01 && c <= 0xFF09); // full-width forms

  static bool _isOpeningPunctuation(int c) =>
      c == 0x28 || c == 0x5B || c == 0x7B || c == 0xAB || c == 0x201C;

  static bool _isCombining(int c) =>
      (c >= 0x0300 && c <= 0x036F) || (c >= 0x1AB0 && c <= 0x1AFF);

  /// Scripts written without spaces between words.
  static bool _noSpace(int c) =>
      (c >= 0x3040 && c <= 0x30FF) || // Hiragana, Katakana
      (c >= 0x3400 && c <= 0x4DBF) || // CJK extension A
      (c >= 0x4E00 && c <= 0x9FFF) || // CJK unified ideographs
      (c >= 0xF900 && c <= 0xFAFF) || // CJK compatibility ideographs
      (c >= 0x3000 && c <= 0x303F) || // CJK punctuation
      (c >= 0xFF00 && c <= 0xFFEF) || // Half/full-width forms
      (c >= 0x0E00 && c <= 0x0E7F) || // Thai
      (c >= 0x0E80 && c <= 0x0EFF) || // Lao
      (c >= 0x1000 && c <= 0x109F) || // Myanmar
      (c >= 0x1780 && c <= 0x17FF); // Khmer
}
