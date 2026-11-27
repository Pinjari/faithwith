import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Opens the top-bar menu and picks [label] (New chat, Continue last chat,
/// Prayer Journal, Profile or Settings).
Future<void> openMenuItem(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('Menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

/// Profile now lives in the top-bar menu, next to Prayer Journal and Settings.
Future<void> openProfile(WidgetTester tester) async =>
    openMenuItem(tester, 'Profile');

/// Settings is a separate destination from Profile in the top-bar menu.
Future<void> openSettings(WidgetTester tester) async =>
    openMenuItem(tester, 'Settings');

/// Returns from Journal/Profile to Home through the AppBar back button.
Future<void> openHome(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Back to Home'));
  await tester.pumpAndSettle();
}

/// The Chat feed's own scrollable (carousels inside it scroll sideways).
Finder chatFeedScrollable() => find
    .descendant(
      of: find.byKey(const Key('chat-feed')),
      matching: find.byType(Scrollable),
    )
    .first;
