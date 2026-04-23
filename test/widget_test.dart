import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:revrag_monitoring_demo/main.dart';
import 'package:revrag_monitoring_demo/screen_capture_service.dart';

void main() {
  const routeConfig = MonitoringRouteConfig();

  testWidgets('shows welcome screen entry point', (WidgetTester tester) async {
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
    expect(find.text('Monitoring Active (Silent Mode)'), findsOneWidget);
  });
}
