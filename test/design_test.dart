// Guards the mobile design system: the login screen must render inside a
// small phone viewport without overflow, using the shared AppTheme.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:icc_record_scanner/main.dart';

void main() {
  testWidgets('shared theme exposes the Amtel palette and control styling', (tester) async {
    final theme = AppTheme.light;
    expect(theme.colorScheme.primary, AppConfig.brandRed);
    expect(theme.scaffoldBackgroundColor, AppConfig.pageBg);
    expect(theme.useMaterial3, isTrue);
    expect(theme.filledButtonTheme.style?.minimumSize?.resolve({}), const Size(64, 48));
    expect(theme.inputDecorationTheme.focusedBorder, isNotNull);
    expect(theme.navigationBarTheme.height, 68);
    expect(theme.snackBarTheme.behavior, SnackBarBehavior.floating);
  });

  testWidgets('login fits a 360x800 phone viewport with no overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: LoginPage(onSignedIn: () async {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('SIM Registry'), findsOneWidget);
    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.text('Sign in'), findsNWidgets(2)); // heading + button
    expect(tester.takeException(), isNull);
  });
}
