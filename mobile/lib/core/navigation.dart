import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Index of the visible top-level screen: 0 Chat (Home), 1 Journal,
/// 2 Profile, 3 Settings. The shell keeps all destinations alive in an
/// `IndexedStack`, so the conversation and composer draft survive visits.
///
/// Lives in core so screens can react to leaving a screen (for example to
/// stop a running voice recording) without importing the app shell.
final selectedTabProvider = StateProvider<int>((ref) => 0, dependencies: []);

/// Top-level screens, by [selectedTabProvider] index.
abstract final class AppTab {
  static const chat = 0;
  static const journal = 1;
  static const profile = 2;
  static const settings = 3;
  static const bible = 4;
}

/// Focused Chat: after the first send (or Continue last chat) the Home
/// landing content steps aside so the conversation and composer have
/// the screen. The AppBar back button and system back return to Home.
final chatFocusedProvider = StateProvider<bool>(
  (ref) => false,
  dependencies: [],
);

/// The Chat screen's own New chat and Continue last chat actions, exposed to
/// the top menu. The Chat screen binds them after each frame; the menu only
/// calls them, so there is exactly one implementation of each.
class ChatMenuActions extends ChangeNotifier {
  VoidCallback? _newChat;
  VoidCallback? _continueLast;
  bool _canNewChat = false;
  bool _canContinueLast = false;

  /// A separate conversation can be started now.
  bool get canNewChat => _canNewChat && _newChat != null;

  /// The latest saved conversation can be restored now (signed in, nothing
  /// in the current conversation yet).
  bool get canContinueLast => _canContinueLast && _continueLast != null;

  void bind({
    required VoidCallback newChat,
    required VoidCallback continueLast,
    required bool canNewChat,
    required bool canContinueLast,
  }) {
    _newChat = newChat;
    _continueLast = continueLast;
    if (canNewChat == _canNewChat && canContinueLast == _canContinueLast) {
      return;
    }
    _canNewChat = canNewChat;
    _canContinueLast = canContinueLast;
    notifyListeners();
  }

  void unbind() {
    _newChat = null;
    _continueLast = null;
    _canNewChat = false;
    _canContinueLast = false;
  }

  void newChat() {
    if (canNewChat) _newChat!();
  }

  void continueLast() {
    if (canContinueLast) _continueLast!();
  }
}

final chatMenuActionsProvider = ChangeNotifierProvider<ChatMenuActions>(
  (ref) => ChatMenuActions(),
  dependencies: [],
);
