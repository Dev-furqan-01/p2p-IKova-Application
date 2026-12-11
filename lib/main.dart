import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'core/services/app_lock.dart';
import 'core/services/connectivity_service.dart';
import 'core/services/session_service.dart';
import 'core/services/settings_store.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'theme/app_theme.dart';
import 'widgets/connectivity_banner.dart';
import 'widgets/lock_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Local prefs (theme, privacy, wallpaper…) load before first frame.
  await SettingsStore.instance.load();
  // Firebase init is best-effort: the UI still boots if it fails, but
  // sign-in will surface a clear error instead of silently faking auth.
  try {
    await SessionService.instance.initialize();
  } catch (e) {
    debugPrint('Firebase init failed: $e');
  }
  // App-lock PIN gate — locked on cold start when enabled.
  await AppLock.instance.init();
  // Internet monitoring runs for the whole app lifecycle.
  ConnectivityService.instance.start();
  // Peer verification happens once: anonymous auth + Signal identity
  // persist across restarts, so signed-in installs skip the verify
  // screen and land directly on chats.
  final returning = SessionService.instance.isSignedIn;
  if (returning) {
    unawaited(SessionService.instance.resumeSession());
  }
  runApp(IkovaApp(home: returning ? const HomeScreen() : const LoginScreen()));
}

class IkovaApp extends StatefulWidget {
  const IkovaApp({super.key, required this.home});

  /// LoginScreen for first run, HomeScreen for returning installs.
  final Widget home;

  @override
  State<IkovaApp> createState() => _IkovaAppState();
}

class _IkovaAppState extends State<IkovaApp> {
  @override
  void initState() {
    super.initState();
    SettingsStore.instance.addListener(_onSettings);
    AppLock.instance.addListener(_onSettings);
  }

  void _onSettings() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    SettingsStore.instance.removeListener(_onSettings);
    AppLock.instance.removeListener(_onSettings);
    super.dispose();
  }

  ThemeMode get _themeMode => switch (SettingsStore.instance.themeMode) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'iKova',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: _themeMode,
      // Connectivity banner sits above every screen; the app-lock PIN
      // gate overlays everything while locked.
      builder: (context, child) => Column(
        children: [
          const ConnectivityBanner(),
          Expanded(
            child: Stack(
              children: [
                child ?? const SizedBox.shrink(),
                if (AppLock.instance.locked) const LockScreen(),
              ],
            ),
          ),
        ],
      ),
      home: widget.home,
    );
  }
}
