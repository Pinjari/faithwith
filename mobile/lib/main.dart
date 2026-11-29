import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'core/auth_gate.dart';
import 'core/live_call/live_call_setup.dart';
import 'core/theme.dart';
import 'features/companion_mark.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  if (const bool.fromEnvironment('OFFLINE_PREVIEW')) {
    runApp(const ProviderScope(child: CompanionApp()));
    return;
  }
  try {
    final options = betaFirebaseOptions();
    await Firebase.initializeApp(options: options);
    // Only runs when the build has --dart-define=LIVE_CALL=true; App Check is
    // required by Firebase AI Logic for the Live Call prototype and is not used
    // anywhere else in the app.
    await LiveCallSetup.activate();
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Faith With',
        theme: CompanionTheme.light(),
        darkTheme: CompanionTheme.dark(),
        themeMode: ThemeMode.system,
        home: AuthGate(auth: FirebaseAuth.instance),
      ),
    );
  } catch (_) {
    runApp(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Faith With',
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CompanionMark(size: 72, rounded: true),
                SizedBox(height: 16),
                Text(
                  "Faith With couldn't start. Please check your connection and reopen the app.",
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
