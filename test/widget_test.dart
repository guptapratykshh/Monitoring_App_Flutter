import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:revrag_monitoring_demo/main.dart';

void main() {
  testWidgets('shows welcome screen entry point', (WidgetTester tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => StructureProvider(
          enableScreenshotCapture: false,
          enableTreeLogging: false,
        ),
        child: const MonitoringDemoApp(enableEmbedIntegration: false),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('RevRag Welcome'), findsOneWidget);
    expect(find.text('Monitoring Active (Silent Mode)'), findsOneWidget);
  });
}
