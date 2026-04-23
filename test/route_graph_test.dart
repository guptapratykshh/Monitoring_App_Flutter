import 'package:flutter_test/flutter_test.dart';
import 'package:revrag_monitoring_demo/main.dart';

void main() {
  const config = MonitoringRouteConfig();

  test('buildMonitoringAppRoutes includes all demo route paths', () {
    final routes = buildMonitoringAppRoutes(config);
    expect(routes.keys.toSet(), {
      DemoRoutes.welcome,
      DemoRoutes.form,
      DemoRoutes.banner,
      DemoRoutes.checkout,
      DemoRoutes.formSubmitSuccess,
      DemoRoutes.analytics,
      DemoRoutes.settings,
      DemoRoutes.timeline,
      DemoRoutes.drawerShell,
      DemoRoutes.tabsShell,
      DemoRoutes.webviewBridge,
    });
  });

  test('capture labels are generated from route paths', () {
    expect(config.captureLabelForId('welcome'), 'WELCOME_SCREEN');
    expect(config.captureLabelForId('form_submit_success'),
        'FORM_SUBMIT_SUCCESS_SCREEN');
    expect(config.captureLabelForId('analytics'),
        'ANALYTICS_SCREEN');
    expect(config.captureLabelForId('drawer_shell'), 'DRAWER_SHELL_SCREEN');
  });
}
