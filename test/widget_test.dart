import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:ikova/data/mock_data.dart';
import 'package:ikova/main.dart';
import 'package:ikova/screens/chat_screen.dart';
import 'package:ikova/screens/home_screen.dart';
import 'package:ikova/screens/login_screen.dart';
import 'package:ikova/screens/media_share_screen.dart';
import 'package:ikova/screens/privacy_security_screen.dart';
import 'package:ikova/screens/profile_screen.dart';
import 'package:ikova/screens/settings_screen.dart';
import 'package:ikova/screens/storage_screen.dart';
import 'package:ikova/theme/app_theme.dart';

/// Phone-sized viewport used to catch RenderFlex overflows.
Future<void> pumpPhone(WidgetTester tester, Widget screen) async {
  tester.view.physicalSize = const Size(1170, 2532); // ~390x844 @3x
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: screen,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  // sqflite has no native impl under `flutter test` — use the ffi one.
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('App boots to peer identity onboarding', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const IkovaApp(home: LoginScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Verify Your'), findsOneWidget);
    expect(find.text('Peer Identity'), findsOneWidget);
    expect(find.text('Register with Peer ID'), findsOneWidget);
  });

  testWidgets('Home screen renders without overflow', (
    WidgetTester tester,
  ) async {
    await pumpPhone(tester, const HomeScreen());
    expect(find.text('Chats'), findsWidgets);
  });

  testWidgets('Chat screen renders without overflow', (
    WidgetTester tester,
  ) async {
    await pumpPhone(tester, ChatScreen(peer: MockData.peers[0]));
    expect(find.text('Maya Chen'), findsWidgets);
  });

  testWidgets('Profile screen renders without overflow', (
    WidgetTester tester,
  ) async {
    await pumpPhone(tester, const ProfileScreen());
    expect(find.text('My Peer QR'), findsOneWidget);
  });

  testWidgets('Settings screen renders without overflow', (
    WidgetTester tester,
  ) async {
    await pumpPhone(tester, const Scaffold(body: SettingsScreen()));
    expect(find.text('Privacy & Security'), findsWidgets);
  });

  testWidgets('Privacy & Security renders without overflow', (
    WidgetTester tester,
  ) async {
    await pumpPhone(tester, const PrivacySecurityScreen());
    expect(find.text('Blocked Contacts'), findsOneWidget);
  });

  testWidgets('Media share renders without overflow', (
    WidgetTester tester,
  ) async {
    await pumpPhone(tester, MediaShareScreen(peer: MockData.peers[1]));
    expect(find.textContaining('selected'), findsWidgets);
  });

  testWidgets('Storage screen renders without overflow', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        home: const StorageScreen(),
      ),
    );
    // The screen loads SQLite/media stats via real async I/O — let it
    // finish inside runAsync, then settle the frame.
    await tester.runAsync(() async {
      await Future.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();
    expect(find.text('Large Files'), findsOneWidget);
  });
}
