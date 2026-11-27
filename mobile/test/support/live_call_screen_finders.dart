import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The call screen shows no state text; the state is the spoken label of the
/// `live-call-status` live region. These find that label.
Finder callState(String label) => find.byWidgetPredicate(
  (w) =>
      w is Semantics &&
      w.key == const Key('live-call-status') &&
      (w.properties.label ?? '').startsWith('Call status: $label.'),
  description: 'call status "$label"',
);

/// Any words in the status label: the detail copy, a notice, the route.
Finder callDetail(String text) => find.byWidgetPredicate(
  (w) =>
      w is Semantics &&
      w.key == const Key('live-call-status') &&
      (w.properties.label ?? '').contains(text),
  description: 'call status containing "$text"',
);
