import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:provider/provider.dart';
import 'package:screenshot/screenshot.dart';
import 'package:embed_flutter/embed_flutter.dart';
import 'package:embed_flutter/src/services/embed_config_service.dart';

import 'screen_capture_service.dart';

const String _demoApiKey = String.fromEnvironment(
  'REVRAG_EMBED_API_KEY',
  defaultValue: 'key_embed_revrag_test_key',
);
const String _demoEmbedUrl = String.fromEnvironment(
  'REVRAG_EMBED_URL',
  defaultValue: '',
);
const bool _demoAutoFill = bool.fromEnvironment(
  'REVRAG_DEMO_AUTOFILL',
  defaultValue: false,
);
const bool _demoStartOfflineSnapshots = bool.fromEnvironment(
  'REVRAG_DEMO_SNAPSHOT_OFFLINE',
  defaultValue: false,
);
const int _demoSnapshotAutoRecoverMs = int.fromEnvironment(
  'REVRAG_DEMO_SNAPSHOT_AUTO_RECOVER_MS',
  defaultValue: 0,
);
const bool _demoSimulateSnapshotBackend = bool.fromEnvironment(
  'REVRAG_DEMO_SNAPSHOT_SIMULATE_BACKEND',
  defaultValue: false,
);
const bool _demoPrefetchOtherRouteComponents = bool.fromEnvironment(
  'REVRAG_DEMO_PREFETCH_ROUTE_COMPONENTS',
  defaultValue: true,
);
const String _demoFlowName = String.fromEnvironment(
  'REVRAG_DEMO_FLOW_NAME',
  defaultValue: 'monitoring_demo',
);
const String _demoAppUserId = String.fromEnvironment(
  'REVRAG_DEMO_APP_USER_ID',
  defaultValue: 'revrag_monitoring_demo_user',
);
const String _demoStartRoute = String.fromEnvironment(
  'REVRAG_DEMO_START_ROUTE',
  defaultValue: '/welcome',
);

class DemoRoutes {
  static const String welcome = '/welcome';
  static const String form = '/form';
  static const String banner = '/banner';
  static const String checkout = '/checkout';
  static const String formSubmitSuccess = '/form-submit-success';
  static const String analytics = '/analytics';
  static const String settings = '/settings';
  static const String timeline = '/timeline';
  static const String drawerShell = '/drawer-shell';
  static const String tabsShell = '/tabs-shell';
}

class MonitoringRouteConfig {
  const MonitoringRouteConfig();

  static const Map<String, String> _idToPath = {
    'welcome': DemoRoutes.welcome,
    'form': DemoRoutes.form,
    'banner': DemoRoutes.banner,
    'checkout': DemoRoutes.checkout,
    'form_submit_success': DemoRoutes.formSubmitSuccess,
    'analytics': DemoRoutes.analytics,
    'settings': DemoRoutes.settings,
    'timeline': DemoRoutes.timeline,
    'drawer_shell': DemoRoutes.drawerShell,
    'tabs_shell': DemoRoutes.tabsShell,
  };

  String get embedFlowName => _demoFlowName;
  String get embedAppUserId => _demoAppUserId;

  String pathForId(String id) {
    final path = _idToPath[id];
    if (path == null) {
      throw StateError('Unknown route id "$id"');
    }
    return path;
  }

  String captureLabelForId(String id) => _captureLabelForPath(pathForId(id));

  Map<String, String> get pathToCaptureLabel => {
        for (final path in _idToPath.values) path: _captureLabelForPath(path),
      };

  String resolveInitialRoutePath([Iterable<String>? declaredRoutes]) {
    final declared = (declaredRoutes ?? _idToPath.values).toSet();
    if (declared.contains(_demoStartRoute)) {
      return _demoStartRoute;
    }
    return declared.contains(DemoRoutes.welcome)
        ? DemoRoutes.welcome
        : declared.first;
  }
}

const _runtimeRouteConfig = MonitoringRouteConfig();

String _captureLabelForPath(String path) {
  final cleaned = path
      .trim()
      .replaceAll('/', '_')
      .replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_|_$'), '');
  return cleaned.isEmpty ? 'SCREEN' : '${cleaned.toUpperCase()}_SCREEN';
}

class _SnapshotNetworkDebugController {
  static final Future<bool> Function(
    Map<String, dynamic> data,
    String apiKey, {
    String? baseUrl,
  }) _onlineSender = EventHelper.sendUserContextUpdate;

  static bool _offline = _demoStartOfflineSnapshots;

  static bool get isOffline => _offline;

  static void initialize() {
    if (_demoSimulateSnapshotBackend) {
      EmbedWidget.debugIsLiveOverride = true;
      EmbedWidget.debugIsWidgetTreeSnapshotEnabledOverride = true;
    }

    setOffline(_offline);
    if (_offline && _demoSnapshotAutoRecoverMs > 0) {
      Timer(Duration(milliseconds: _demoSnapshotAutoRecoverMs), () async {
        setOffline(false);
        await flushNow();
      });
    }
  }

  static void setOffline(bool offline) {
    _offline = offline;
    debugPrint('[SNAPSHOT-NETWORK] mode=${offline ? "offline" : "online"}');
    if (offline) {
      EventHelper.sendUserContextUpdate =
          (_, __, {String? baseUrl}) async => false;
      return;
    }

    if (_demoSimulateSnapshotBackend) {
      EventHelper.sendUserContextUpdate = (
        data,
        apiKey, {
        baseUrl,
      }) async {
        debugPrint(
          '[SNAPSHOT-NETWORK] simulated backend accepted '
          '${data['context']?['screen']}',
        );
        return true;
      };
      return;
    }

    EventHelper.sendUserContextUpdate = _onlineSender;
  }

  static Future<void> flushNow() async {
    await EventHelper.flushWidgetTreeSnapshotQueue();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final routeConfig = _runtimeRouteConfig;
  final routes = buildMonitoringAppRoutes(routeConfig);
  EmbedConfigService().setAppUserId(routeConfig.embedAppUserId);
  final resolvedEmbedUrl = await _resolveDemoEmbedUrl();
  embedInitialize(
    _demoApiKey,
    flowName: routeConfig.embedFlowName,
    embedUrl: resolvedEmbedUrl,
  );
  _SnapshotNetworkDebugController.initialize();
  runApp(
    MultiProvider(
      providers: [
        Provider<MonitoringRouteConfig>.value(value: routeConfig),
        ChangeNotifierProvider(create: (_) => ScreenCaptureService()),
      ],
      child: const MonitoringDemoApp(),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
    final initialRoute = routeConfig.resolveInitialRoutePath(routes.keys);
    final initialCaptureLabel =
        routeConfig.pathToCaptureLabel[initialRoute] ?? initialRoute;
    // Route catalog for the workspace is published by the embed SDK via
    // discoverMaterialAppNamedRoutes + EmbedRouteManager (no manual registration).
    final shellRoutes = discoverMaterialAppNamedRoutes();
    embedEvent(
      EventKeys.USER_DATA,
      UserEventPayload(
        app_user_id: routeConfig.embedAppUserId,
        data: {
          'name': 'Monitoring Demo User',
          'screen': initialCaptureLabel,
          'flow': routeConfig.embedFlowName,
          'initial_route': initialRoute,
          'named_routes_discovered_from_app_shell': shellRoutes,
        },
      ),
      flowName: routeConfig.embedFlowName,
    );

    // Start each session with a clean discovered route-catalog row so the
    // platform graph reflects only this app run.
    embedEvent(
      EventKeys.ANALYTICS_DATA,
      AnalyticsDataEventPayload(
        event_name: 'app_routes_catalog',
        data: {
          'routes': <String>[],
          'route_count': 0,
          'source': 'session.reset.startup',
          'route_edges': <Map<String, String>>[],
        },
      ),
      flowName: routeConfig.embedFlowName,
    );
  });
}

Map<String, WidgetBuilder> buildMonitoringAppRoutes(
  MonitoringRouteConfig config,
) {
  String p(String id) => config.pathForId(id);
  return <String, WidgetBuilder>{
    p('welcome'): (_) => const WelcomeScreen(),
    p('form'): (_) => const FormScreen(),
    p('banner'): (_) => const BannerScreen(),
    p('checkout'): (_) => const PaymentCheckoutScreen(),
    p('form_submit_success'): (_) => const FormSubmitSuccessScreen(),
    p('analytics'): (_) => const AnalyticsDashboardScreen(),
    p('settings'): (_) => const SettingsAutomationScreen(),
    p('timeline'): (_) => const IncidentTimelineScreen(),
    p('drawer_shell'): (_) => const DrawerNavigationHubScreen(),
    p('tabs_shell'): (_) => const BottomTabsShellScreen(),
  };
}

Future<String> _resolveDemoEmbedUrl() async {
  if (_demoEmbedUrl.isNotEmpty) {
    return _demoEmbedUrl;
  }

  // Prefer the local backend used by this workspace so published screen and
  // route events land in the same sandbox instance as the frontend.
  const localBackendUrl = 'http://127.0.0.1:8000';
  return localBackendUrl;
}

// ── Monitoring wrapper ────────────────────────────────────────────────────────

/// Wraps a screen and triggers one capture the moment the first frame is drawn.
class ScreenMonitor extends StatefulWidget {
  final Widget child;
  final String screenName;

  const ScreenMonitor({
    super.key,
    required this.child,
    required this.screenName,
  });

  @override
  State<ScreenMonitor> createState() => _ScreenMonitorState();
}

class _ScreenMonitorState extends State<ScreenMonitor> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Provider.of<ScreenCaptureService>(context, listen: false)
          .captureOnLanding(context, widget.screenName);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ── Debug overlay (debug builds only) ────────────────────────────────────────

class _DebugCaptureStatus extends StatelessWidget {
  const _DebugCaptureStatus();

  @override
  Widget build(BuildContext context) {
    if (!kDebugMode) return const SizedBox.shrink();

    return Consumer<ScreenCaptureService>(
      builder: (_, svc, __) {
        if (svc.lastScreen == null) {
          return const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              'Capture: pending…',
              style: TextStyle(fontSize: 12, color: Colors.black54),
              textAlign: TextAlign.center,
            ),
          );
        }

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color.fromRGBO(0, 0, 0, 0.05),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.black12),
          ),
          child: Column(
            children: [
              Text(
                'Screen: ${svc.lastScreen}',
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                'Captures: ${svc.captureCount}',
                style: const TextStyle(fontSize: 11, color: Colors.black54),
              ),
              if (svc.lastJsonPath != null) ...[
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: svc.lastJsonPath!),
                    );
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('JSON path copied')),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy, size: 14),
                  label: const Text('Copy JSON path',
                      style: TextStyle(fontSize: 11)),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _SnapshotNetworkDebugPanel extends StatefulWidget {
  const _SnapshotNetworkDebugPanel();

  @override
  State<_SnapshotNetworkDebugPanel> createState() =>
      _SnapshotNetworkDebugPanelState();
}

class _SnapshotNetworkDebugPanelState
    extends State<_SnapshotNetworkDebugPanel> {
  Timer? _pollTimer;
  int _queueCount = 0;
  bool get _offline => _SnapshotNetworkDebugController.isOffline;

  @override
  void initState() {
    super.initState();
    _refreshQueueCount();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _refreshQueueCount();
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshQueueCount() async {
    setState(() {
      _queueCount = EventHelper.widgetTreeSnapshotQueueCount;
    });
  }

  Future<void> _goOffline() async {
    _SnapshotNetworkDebugController.setOffline(true);
    await _refreshQueueCount();
  }

  Future<void> _goOnlineAndFlush() async {
    _SnapshotNetworkDebugController.setOffline(false);
    await _SnapshotNetworkDebugController.flushNow();
    await _refreshQueueCount();
  }

  @override
  Widget build(BuildContext context) {
    if (!kDebugMode) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(0, 0, 0, 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.black12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Snapshot uploads: ${_offline ? "OFFLINE" : "ONLINE"}',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            'Queued screens: $_queueCount',
            style: const TextStyle(fontSize: 11, color: Colors.black54),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: _offline ? null : _goOffline,
                child: const Text('Go Offline'),
              ),
              FilledButton.tonal(
                onPressed: _offline ? _goOnlineAndFlush : _goOnlineAndFlush,
                child: const Text('Go Online + Flush'),
              ),
              TextButton(
                onPressed: _refreshQueueCount,
                child: const Text('Refresh Count'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Application root ──────────────────────────────────────────────────────────

class MonitoringDemoApp extends StatefulWidget {
  final bool enableEmbedIntegration;

  const MonitoringDemoApp({super.key, this.enableEmbedIntegration = true});

  @override
  State<MonitoringDemoApp> createState() => _MonitoringDemoAppState();
}

class _MonitoringDemoAppState extends State<MonitoringDemoApp>
    with WidgetsBindingObserver {
  bool _prefetchScheduled = false;
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  Timer? _sessionEndResetTimer;
  static const Duration _sessionEndResetDelay = Duration(seconds: 25);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessionEndResetTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.resumed:
        _sessionEndResetTimer?.cancel();
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        _sessionEndResetTimer?.cancel();
        _sessionEndResetTimer = Timer(_sessionEndResetDelay, () {
          if (!mounted) {
            return;
          }
          _publishSessionRouteCatalogReset(reason: 'background_timeout');
        });
        break;
      case AppLifecycleState.detached:
        _sessionEndResetTimer?.cancel();
        _publishSessionRouteCatalogReset(reason: 'app_detached');
        break;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_prefetchScheduled || !_demoPrefetchOtherRouteComponents) {
      return;
    }
    _prefetchScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_prefetchOtherRoutesOffstage());
    });
  }

  Future<void> _prefetchOtherRoutesOffstage() async {
    BuildContext? navContext = _navigatorKey.currentContext;
    var attempts = 0;
    while (mounted && navContext == null && attempts < 12) {
      attempts += 1;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      navContext = _navigatorKey.currentContext;
    }
    if (!mounted || navContext == null) {
      debugPrint('[CAPTURE] offstage prefetch skipped → navigator not ready');
      return;
    }

    final routeConfig = Provider.of<MonitoringRouteConfig>(context, listen: false);
    final capture = Provider.of<ScreenCaptureService>(context, listen: false);
    final routes = buildMonitoringAppRoutes(routeConfig);
    final initial = routeConfig.resolveInitialRoutePath();
    final overlay = _navigatorKey.currentState?.overlay;

    for (final entry in routes.entries) {
      final path = entry.key;
      if (path == initial) {
        continue;
      }
      final label = routeConfig.pathToCaptureLabel[path] ?? _fallbackScreenLabel(path);
      await capture.captureOffstageRoute(
        navContext,
        screenName: label,
        routeBuilder: entry.value,
        flowName: routeConfig.embedFlowName,
        overlayState: overlay,
      );

      // Keep route graph dynamic and complete from fetched screens:
      // while prefetching each discovered route, register directional
      // transitions so the platform graph does not leave fetched nodes isolated.
      await EmbedRouteManager().registerRouteTransition(
        initial,
        path,
        flowName: routeConfig.embedFlowName,
      );
      await EmbedRouteManager().registerRouteTransition(
        path,
        initial,
        flowName: routeConfig.embedFlowName,
      );
    }
  }

  void _publishSessionRouteCatalogReset({required String reason}) {
    final routeConfig = Provider.of<MonitoringRouteConfig>(context, listen: false);
    embedEvent(
      EventKeys.ANALYTICS_DATA,
      AnalyticsDataEventPayload(
        event_name: 'app_routes_catalog',
        data: {
          'routes': <String>[],
          'route_count': 0,
          'source': 'session.reset.$reason',
          'route_edges': <Map<String, String>>[],
        },
      ),
      flowName: routeConfig.embedFlowName,
    );
  }

  String _fallbackScreenLabel(String path) {
    final cleaned = path
        .trim()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned.isEmpty ? 'SCREEN' : cleaned.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final routeConfig =
        Provider.of<MonitoringRouteConfig>(context, listen: false);
    final routes = buildMonitoringAppRoutes(routeConfig);
    final app = Screenshot(
      controller:
          Provider.of<ScreenCaptureService>(context).screenshotController,
      child: MaterialApp(
        navigatorKey: _navigatorKey,
        title: 'RevRag Monitoring Demo',
        debugShowCheckedModeBanner: false,
        navigatorObservers:
            widget.enableEmbedIntegration ? [EmbedNavigatorObserver()] : const [],
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
          useMaterial3: true,
        ),
        initialRoute: routeConfig.resolveInitialRoutePath(),
        routes: routes,
      ),
    );

    if (!widget.enableEmbedIntegration) return app;

    return EmbedWidget(
      showEmbedWidget: true,
      showOnAllRoutes: false,
      usePlatformRouteAllowlist: true,
      child: app,
    );
  }
}

// ── Screens ───────────────────────────────────────────────────────────────────

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('welcome'),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('RevRag Welcome'),
          backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: Column(
                children: [
                  const Icon(Icons.security, size: 80, color: Colors.deepPurple),
                  const SizedBox(height: 20),
                  const Text(
                    'Monitoring Active (Silent Mode)',
                    style: TextStyle(fontStyle: FontStyle.italic),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 28),
                  ElevatedButton(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('form')),
                    child: const Text('Go to Registration Form'),
                  ),
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('banner')),
                    child: const Text('View Content Banner'),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonal(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('checkout')),
                    child: const Text('💳 Checkout & Payment'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('analytics')),
                    icon: const Icon(Icons.analytics_outlined),
                    label: const Text('Open Analytics Dashboard'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('settings')),
                    icon: const Icon(Icons.tune),
                    label: const Text('Open Automation Settings'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('timeline')),
                    icon: const Icon(Icons.timeline),
                    label: const Text('View Incident Timeline'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pushNamed(
                        context, rc.pathForId('drawer_shell')),
                    icon: const Icon(Icons.menu_open),
                    label: const Text('Open Drawer Navigation Demo'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('tabs_shell')),
                    icon: const Icon(Icons.dashboard_customize_outlined),
                    label: const Text('Open Bottom Tabs Demo'),
                  ),
                  const SizedBox(height: 20),
                  const _DebugCaptureStatus(),
                  const SizedBox(height: 12),
                  const _SnapshotNetworkDebugPanel(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Form Screen ───────────────────────────────────────────────────────────────

class FormScreen extends StatefulWidget {
  const FormScreen({super.key});

  @override
  State<FormScreen> createState() => _FormScreenState();
}

class _FormScreenState extends State<FormScreen> {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _trackingEnabled = true;
  Timer? _semanticCaptureDebounce;

  @override
  void initState() {
    super.initState();
    _usernameController.addListener(_scheduleSemanticCapture);
    _emailController.addListener(_scheduleSemanticCapture);
    _passwordController.addListener(_scheduleSemanticCapture);
    if (_demoAutoFill) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _usernameController.text = 'demo_user';
        _emailController.text = 'demo@example.com';
        _passwordController.text = 'demo-password';
        setState(() => _trackingEnabled = false);
        _scheduleSemanticCapture();
      });
    }
  }

  @override
  void dispose() {
    _semanticCaptureDebounce?.cancel();
    _usernameController.removeListener(_scheduleSemanticCapture);
    _emailController.removeListener(_scheduleSemanticCapture);
    _passwordController.removeListener(_scheduleSemanticCapture);
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _scheduleSemanticCapture() {
    _semanticCaptureDebounce?.cancel();
    _semanticCaptureDebounce = Timer(
      const Duration(milliseconds: 250),
      () {
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final rc =
              Provider.of<MonitoringRouteConfig>(context, listen: false);
          Provider.of<ScreenCaptureService>(context, listen: false)
              .captureOnLanding(context, rc.captureLabelForId('form'));
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('form'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Registration Form')),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              TextFormField(
                controller: _usernameController,
                decoration: const InputDecoration(
                    labelText: 'Username', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _emailController,
                decoration: const InputDecoration(
                    labelText: 'Email Address', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _passwordController,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: 'Password', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 20),
              CheckboxListTile(
                value: _trackingEnabled,
                onChanged: (v) {
                  setState(() => _trackingEnabled = v ?? false);
                  _scheduleSemanticCapture();
                },
                title: const Text('Demo tracking toggle'),
                subtitle:
                    const Text('Use this screen to verify checkbox logging'),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const FormSubmitSuccessScreen(),
                      settings: RouteSettings(
                        name: rc.pathForId('form_submit_success'),
                      ),
                    ),
                  ),
                  child: const Text('SUBMIT DATA'),
                ),
              ),
              const SizedBox(height: 20),
              const _DebugCaptureStatus(),
              const SizedBox(height: 12),
              const _SnapshotNetworkDebugPanel(),
            ],
          ),
        ),
      ),
    );
  }
}

class FormSubmitSuccessScreen extends StatelessWidget {
  const FormSubmitSuccessScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('form_submit_success'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Submission Complete')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.check_circle_outline,
                  size: 72,
                  color: Colors.green,
                ),
                const SizedBox(height: 16),
                const Text(
                  'Form submitted successfully.',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 10),
                const Text(
                  'This is a sample post-submit screen and the in-app embedded widget is disabled here.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton.tonal(
                  onPressed: () =>
                      Navigator.pushNamedAndRemoveUntil(
                    context,
                    rc.pathForId('welcome'),
                    (route) => false,
                  ),
                  child: const Text('Back to Welcome'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Banner Screen ─────────────────────────────────────────────────────────────

class BannerScreen extends StatelessWidget {
  const BannerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('banner'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Rich Content Banner')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Container(
              height: 150,
              decoration: BoxDecoration(
                color: Colors.deepPurple.shade100,
                borderRadius: BorderRadius.circular(15),
              ),
              child: const Center(
                child: Text(
                  'PROMOTION BANNER #1',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
            const SizedBox(height: 30),
            const Text(
              'Application Monitoring Overview',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 15),
            const Text(
              'This screen contains multiple paragraphs to test the tree walking depth. '
              'Every paragraph widget is tracked and logged in the console structure upon landing. '
              'Additionally, a silent snapshot of this scrolling content is being taken and saved '
              'to your local storage without interruption.',
              style: TextStyle(height: 1.5),
            ),
            const SizedBox(height: 15),
            const Text(
              'Silent screen capture is similar to Hubstaff behavior where the user experience '
              'is not impacted while data is captured for auditing and support purposes.',
              style: TextStyle(height: 1.5, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Payment / Checkout Screen ─────────────────────────────────────────────────

class PaymentCheckoutScreen extends StatefulWidget {
  const PaymentCheckoutScreen({super.key});

  @override
  State<PaymentCheckoutScreen> createState() => _PaymentCheckoutScreenState();
}

class _PaymentCheckoutScreenState extends State<PaymentCheckoutScreen> {
  final TextEditingController _cardholderController = TextEditingController();
  final TextEditingController _cardNumberController = TextEditingController();
  final TextEditingController _expiryController = TextEditingController();
  final TextEditingController _cvvController = TextEditingController();
  final TextEditingController _couponController = TextEditingController();
  Timer? _semanticCaptureDebounce;

  @override
  void initState() {
    super.initState();
    _cardholderController.addListener(_scheduleSemanticCapture);
    _cardNumberController.addListener(_scheduleSemanticCapture);
    _expiryController.addListener(_scheduleSemanticCapture);
    _cvvController.addListener(_scheduleSemanticCapture);
    _couponController.addListener(_scheduleSemanticCapture);
    if (_demoAutoFill) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _cardholderController.text = 'Demo User';
        _cardNumberController.text = '4242424242424242';
        _expiryController.text = '12/29';
        _cvvController.text = '123';
        _couponController.text = 'REVRAG50';
        _scheduleSemanticCapture();
      });
    }
  }

  @override
  void dispose() {
    _semanticCaptureDebounce?.cancel();
    _cardholderController.removeListener(_scheduleSemanticCapture);
    _cardNumberController.removeListener(_scheduleSemanticCapture);
    _expiryController.removeListener(_scheduleSemanticCapture);
    _cvvController.removeListener(_scheduleSemanticCapture);
    _couponController.removeListener(_scheduleSemanticCapture);
    _cardholderController.dispose();
    _cardNumberController.dispose();
    _expiryController.dispose();
    _cvvController.dispose();
    _couponController.dispose();
    super.dispose();
  }

  void _scheduleSemanticCapture() {
    _semanticCaptureDebounce?.cancel();
    _semanticCaptureDebounce = Timer(
      const Duration(milliseconds: 250),
      () {
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final rc =
              Provider.of<MonitoringRouteConfig>(context, listen: false);
          Provider.of<ScreenCaptureService>(context, listen: false)
              .captureOnLanding(context, rc.captureLabelForId('checkout'));
        });
      },
    );
  }

  Future<void> _openSubmitSuccessScreen() async {
    if (!mounted) return;
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    try {
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute(
          builder: (_) => const FormSubmitSuccessScreen(),
          settings: RouteSettings(name: rc.pathForId('form_submit_success')),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to open success screen')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('checkout'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Review & Pay')),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Order Items (2)',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
              ),
              const ListTile(
                leading: Icon(Icons.shopping_bag),
                title: Text('RevRag Pro License'),
                subtitle: Text('\$99.00'),
              ),
              const ListTile(
                leading: Icon(Icons.cloud_done),
                title: Text('AI Storage Addon'),
                subtitle: Text('\$15.00'),
              ),
              const Divider(),
              const SizedBox(height: 10),
              const Text(
                'Payment Details',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _cardholderController,
                decoration: const InputDecoration(
                  labelText: 'Cardholder Name',
                  prefixIcon: Icon(Icons.person),
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _cardNumberController,
                decoration: const InputDecoration(
                  labelText: 'Card Number',
                  prefixIcon: Icon(Icons.credit_card),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _expiryController,
                      decoration: const InputDecoration(labelText: 'MM/YY'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextFormField(
                      controller: _cvvController,
                      decoration: const InputDecoration(labelText: 'CVV'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 30),
              const Text(
                'Apply Coupon',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _couponController,
                      decoration: const InputDecoration(
                          hintText: 'Enter code (e.g. REVRAG50)'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () {
                      _scheduleSemanticCapture();
                    },
                    child: const Text('APPLY'),
                  ),
                ],
              ),
              const SizedBox(height: 30),
              Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [Text('Subtotal'), Text('\$114.00')],
                    ),
                    SizedBox(height: 5),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [Text('Tax'), Text('\$4.50')],
                    ),
                    Divider(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Total Amount',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        Text('\$118.50',
                            style: TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 18)),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 30),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton(
                  onPressed: _openSubmitSuccessScreen,
                  child: const Text('PAY SECURELY NOW'),
                ),
              ),
              const SizedBox(height: 20),
              const _DebugCaptureStatus(),
              const SizedBox(height: 12),
              const _SnapshotNetworkDebugPanel(),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Analytics Dashboard Screen ────────────────────────────────────────────────

class AnalyticsDashboardScreen extends StatefulWidget {
  const AnalyticsDashboardScreen({super.key});

  @override
  State<AnalyticsDashboardScreen> createState() =>
      _AnalyticsDashboardScreenState();
}

class _AnalyticsDashboardScreenState extends State<AnalyticsDashboardScreen> {
  Timer? _semanticCaptureDebounce;
  bool _showOnlyCritical = false;

  @override
  void dispose() {
    _semanticCaptureDebounce?.cancel();
    super.dispose();
  }

  void _scheduleSemanticCapture() {
    _semanticCaptureDebounce?.cancel();
    _semanticCaptureDebounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
      Provider.of<ScreenCaptureService>(context, listen: false)
          .captureOnLanding(context, rc.captureLabelForId('analytics'));
    });
  }

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('analytics'),
      child: DefaultTabController(
        length: 3,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Analytics Dashboard'),
            bottom: const TabBar(
              tabs: [
                Tab(text: 'Funnels'),
                Tab(text: 'Latency'),
                Tab(text: 'Quality'),
              ],
            ),
          ),
          body: Column(
            children: [
              SwitchListTile(
                title: const Text('Show only critical anomalies'),
                subtitle: const Text('Filters the cards to high-priority items'),
                value: _showOnlyCritical,
                onChanged: (value) {
                  setState(() => _showOnlyCritical = value);
                  _scheduleSemanticCapture();
                },
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _AnalyticsCardsTab(
                      cards: _showOnlyCritical
                          ? const [
                              ('Checkout Drop', '17.2%', true),
                              ('OTP Timeout', '8.4%', true),
                            ]
                          : const [
                              ('Checkout Drop', '17.2%', true),
                              ('OTP Timeout', '8.4%', true),
                              ('Banner CTR', '+2.1%', false),
                            ],
                    ),
                    const _AnalyticsCardsTab(
                      cards: [
                        ('P95 API latency', '684ms', true),
                        ('P99 widget render', '410ms', false),
                        ('Network retries', '12', false),
                      ],
                    ),
                    const _AnalyticsCardsTab(
                      cards: [
                        ('Transcript confidence', '93%', false),
                        ('Context precision', '89%', false),
                        ('Route-match misses', '4', true),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('settings')),
                    child: const Text('Open Settings'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonal(
                    onPressed: () =>
                        Navigator.pushNamed(context, rc.pathForId('timeline')),
                    child: const Text('View Timeline'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AnalyticsCardsTab extends StatelessWidget {
  final List<(String, String, bool)> cards;

  const _AnalyticsCardsTab({required this.cards});

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemBuilder: (_, index) {
        final (title, value, critical) = cards[index];
        return ListTile(
          tileColor: critical
              ? const Color.fromRGBO(255, 0, 0, 0.08)
              : const Color.fromRGBO(0, 0, 0, 0.03),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Text(title),
          subtitle: Text(critical ? 'critical anomaly' : 'stable'),
          trailing: Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      },
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemCount: cards.length,
    );
  }
}

// ── Settings / Automation Screen ─────────────────────────────────────────────

class SettingsAutomationScreen extends StatefulWidget {
  const SettingsAutomationScreen({super.key});

  @override
  State<SettingsAutomationScreen> createState() =>
      _SettingsAutomationScreenState();
}

class _SettingsAutomationScreenState extends State<SettingsAutomationScreen> {
  bool _autoEscalation = true;
  bool _notifySlack = true;
  String _riskMode = 'balanced';
  double _confidenceThreshold = 0.75;

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('settings'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Automation Settings')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SwitchListTile(
              title: const Text('Auto escalation'),
              subtitle: const Text('Escalate severe incidents automatically'),
              value: _autoEscalation,
              onChanged: (value) => setState(() => _autoEscalation = value),
            ),
            SwitchListTile(
              title: const Text('Slack notifications'),
              subtitle: const Text('Push alerts to #monitoring-live'),
              value: _notifySlack,
              onChanged: (value) => setState(() => _notifySlack = value),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: _riskMode,
              decoration: const InputDecoration(
                labelText: 'Risk Mode',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 'strict', child: Text('Strict')),
                DropdownMenuItem(value: 'balanced', child: Text('Balanced')),
                DropdownMenuItem(value: 'relaxed', child: Text('Relaxed')),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _riskMode = value);
              },
            ),
            const SizedBox(height: 18),
            Text(
              'Confidence Threshold (${(_confidenceThreshold * 100).toStringAsFixed(0)}%)',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Slider(
              value: _confidenceThreshold,
              min: 0.4,
              max: 0.95,
              divisions: 11,
              onChanged: (value) => setState(() => _confidenceThreshold = value),
            ),
            const SizedBox(height: 18),
            ExpansionTile(
              title: const Text('Advanced Conditions'),
              subtitle: const Text('Complex multi-signal trigger settings'),
              children: const [
                ListTile(
                  title: Text('Condition A: Route mismatch + high latency'),
                ),
                ListTile(
                  title: Text('Condition B: Error burst > 5 in 2 min'),
                ),
                ListTile(
                  title: Text('Condition C: Intent drift confidence < 60%'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () =>
                  Navigator.pushNamed(context, rc.pathForId('timeline')),
              child: const Text('Go To Incident Timeline'),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Incident Timeline Screen ─────────────────────────────────────────────────

class IncidentTimelineScreen extends StatefulWidget {
  const IncidentTimelineScreen({super.key});

  @override
  State<IncidentTimelineScreen> createState() => _IncidentTimelineScreenState();
}

class _IncidentTimelineScreenState extends State<IncidentTimelineScreen> {
  int _currentStep = 1;

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('timeline'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Incident Timeline')),
        body: Stepper(
          currentStep: _currentStep,
          onStepTapped: (step) => setState(() => _currentStep = step),
          controlsBuilder: (context, details) {
            return Row(
              children: [
                TextButton(
                  onPressed: details.onStepContinue,
                  child: const Text('Next'),
                ),
                TextButton(
                  onPressed: details.onStepCancel,
                  child: const Text('Back'),
                ),
              ],
            );
          },
          onStepContinue: () {
            setState(() => _currentStep = (_currentStep + 1).clamp(0, 3));
          },
          onStepCancel: () {
            setState(() => _currentStep = (_currentStep - 1).clamp(0, 3));
          },
          steps: const [
            Step(
              title: Text('Event Detected'),
              content: Text('Checkout latency crossed 600ms threshold'),
            ),
            Step(
              title: Text('Context Snapshot'),
              content: Text('Widget tree + screenshot collected and uploaded'),
            ),
            Step(
              title: Text('Routing Decision'),
              content: Text('Escalated to payment QA squad automatically'),
            ),
            Step(
              title: Text('Resolution'),
              content: Text('Rollback complete, flow health restored'),
            ),
          ],
        ),
        bottomNavigationBar: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () =>
                      Navigator.pushNamed(context, rc.pathForId('checkout')),
                  child: const Text('Open Checkout'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.tonal(
                  onPressed: () => Navigator.pushNamed(
                    context,
                    rc.pathForId('form_submit_success'),
                  ),
                  child: const Text('Open Success Screen'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Drawer Navigation Demo ────────────────────────────────────────────────────

class DrawerNavigationHubScreen extends StatelessWidget {
  const DrawerNavigationHubScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    return ScreenMonitor(
      screenName: rc.captureLabelForId('drawer_shell'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Drawer Navigation Hub')),
        drawer: Drawer(
          child: ListView(
            children: [
              const DrawerHeader(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Text(
                    'RevRag Drawer Menu',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.home_outlined),
                title: const Text('Welcome'),
                onTap: () => Navigator.pushNamedAndRemoveUntil(
                  context,
                  rc.pathForId('welcome'),
                  (route) => false,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.analytics_outlined),
                title: const Text('Analytics'),
                onTap: () => Navigator.pushNamed(
                  context,
                  rc.pathForId('analytics'),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: const Text('Automation Settings'),
                onTap: () => Navigator.pushNamed(
                  context,
                  rc.pathForId('settings'),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.tab),
                title: const Text('Bottom Tabs Demo'),
                onTap: () => Navigator.pushNamed(
                  context,
                  rc.pathForId('tabs_shell'),
                ),
              ),
            ],
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Open the drawer from top-left and navigate to connected routes.',
              style: TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: () => Navigator.pushNamed(
                context,
                rc.pathForId('checkout'),
              ),
              child: const Text('Go To Checkout'),
            ),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: () => Navigator.pushNamed(
                context,
                rc.pathForId('timeline'),
              ),
              child: const Text('Open Timeline'),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Bottom Tabs Demo ──────────────────────────────────────────────────────────

class BottomTabsShellScreen extends StatefulWidget {
  const BottomTabsShellScreen({super.key});

  @override
  State<BottomTabsShellScreen> createState() => _BottomTabsShellScreenState();
}

class _BottomTabsShellScreenState extends State<BottomTabsShellScreen> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    final tabCaptureLabels = <String>[
      '${rc.captureLabelForId('tabs_shell')}_HOME',
      '${rc.captureLabelForId('tabs_shell')}_REPORTS',
      '${rc.captureLabelForId('tabs_shell')}_PROFILE',
    ];

    return ScreenMonitor(
      screenName: tabCaptureLabels[_index],
      child: Scaffold(
        appBar: AppBar(title: const Text('Bottom Tabs Shell')),
        body: IndexedStack(
          index: _index,
          children: [
            _TabsHomePane(
              onOpenBanner: () =>
                  Navigator.pushNamed(context, rc.pathForId('banner')),
              onOpenDrawerDemo: () =>
                  Navigator.pushNamed(context, rc.pathForId('drawer_shell')),
            ),
            _TabsReportsPane(
              onOpenAnalytics: () =>
                  Navigator.pushNamed(context, rc.pathForId('analytics')),
              onOpenTimeline: () =>
                  Navigator.pushNamed(context, rc.pathForId('timeline')),
            ),
            _TabsProfilePane(
              onOpenSettings: () =>
                  Navigator.pushNamed(context, rc.pathForId('settings')),
              onOpenForm: () =>
                  Navigator.pushNamed(context, rc.pathForId('form')),
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: (next) => setState(() => _index = next),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: 'Home',
            ),
            NavigationDestination(
              icon: Icon(Icons.bar_chart_outlined),
              selectedIcon: Icon(Icons.bar_chart),
              label: 'Reports',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline),
              selectedIcon: Icon(Icons.person),
              label: 'Profile',
            ),
          ],
        ),
      ),
    );
  }
}

class _TabsHomePane extends StatelessWidget {
  final VoidCallback onOpenBanner;
  final VoidCallback onOpenDrawerDemo;

  const _TabsHomePane({
    required this.onOpenBanner,
    required this.onOpenDrawerDemo,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const ListTile(
          leading: Icon(Icons.info_outline),
          title: Text('Home Tab'),
          subtitle: Text('Overview and quick actions'),
        ),
        FilledButton(onPressed: onOpenBanner, child: const Text('Open Banner')),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: onOpenDrawerDemo,
          child: const Text('Open Drawer Demo'),
        ),
      ],
    );
  }
}

class _TabsReportsPane extends StatelessWidget {
  final VoidCallback onOpenAnalytics;
  final VoidCallback onOpenTimeline;

  const _TabsReportsPane({
    required this.onOpenAnalytics,
    required this.onOpenTimeline,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const ListTile(
          leading: Icon(Icons.analytics),
          title: Text('Reports Tab'),
          subtitle: Text('Cross-route metrics and incident trends'),
        ),
        FilledButton.tonal(
          onPressed: onOpenAnalytics,
          child: const Text('Open Analytics'),
        ),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: onOpenTimeline,
          child: const Text('Open Timeline'),
        ),
      ],
    );
  }
}

class _TabsProfilePane extends StatelessWidget {
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenForm;

  const _TabsProfilePane({
    required this.onOpenSettings,
    required this.onOpenForm,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const ListTile(
          leading: Icon(Icons.manage_accounts_outlined),
          title: Text('Profile Tab'),
          subtitle: Text('Configuration and user preference flow'),
        ),
        FilledButton(onPressed: onOpenSettings, child: const Text('Settings')),
        const SizedBox(height: 10),
        OutlinedButton(onPressed: onOpenForm, child: const Text('Open Form')),
      ],
    );
  }
}
