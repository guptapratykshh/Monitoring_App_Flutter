import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:revrag_monitoring_demo/main.dart';
import 'package:revrag_monitoring_demo/screen_capture_service.dart';

/// Exercises every named route and primary actions — use as an automated
/// checklist for local / macOS manual testing.
void main() {
  const routeConfig = MonitoringRouteConfig();

  testWidgets('navigates welcome → form → welcome → banner → welcome → checkout',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MonitoringRouteConfig>.value(value: routeConfig),
          ChangeNotifierProvider(
            create: (_) => ScreenCaptureService(),
          ),
        ],
        child: const MonitoringDemoApp(
          enableEmbedIntegration: false,
          embedBaseUrl: '',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('RevRag Welcome'), findsOneWidget);

    // Form
    await tester.tap(find.text('Go to Registration Form'));
    await tester.pumpAndSettle();
    expect(find.text('Registration Form'), findsOneWidget);
    expect(find.text('SUBMIT DATA'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('RevRag Welcome'), findsOneWidget);

    // Banner
    await tester.tap(find.text('View Content Banner'));
    await tester.pumpAndSettle();
    expect(find.text('Rich Content Banner'), findsOneWidget);
    expect(find.text('PROMOTION BANNER #1'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('RevRag Welcome'), findsOneWidget);

    // Checkout
    await tester.tap(find.textContaining('Checkout & Payment'));
    await tester.pumpAndSettle();
    expect(find.text('Review & Pay'), findsOneWidget);
    expect(find.text('PAY SECURELY NOW'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('RevRag Welcome'), findsOneWidget);
  });
}
