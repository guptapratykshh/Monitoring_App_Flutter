import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:provider/provider.dart';
import 'package:screenshot/screenshot.dart';
import 'package:embed_flutter/embed_flutter.dart';
import 'package:embed_flutter/src/services/embed_config_service.dart';
// Docs: https://docs.revrag.ai/embed/web-view-integration/flutter
// flutter_inappwebview is the package prescribed by the RevRag WebView guide
// because it can delegate microphone permission requests from the website to
// the native layer (via onPermissionRequest). webview_flutter does not expose
// that callback and therefore cannot host the voice-enabled embed agent.
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:permission_handler/permission_handler.dart';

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
const String _demoWebviewRoutePathOverride = String.fromEnvironment(
  'REVRAG_DEMO_WEBVIEW_ROUTE_PATH',
  defaultValue: '',
);
const String _demoNativeHandoffTargetRoutePathOverride = String.fromEnvironment(
  'REVRAG_DEMO_NATIVE_HANDOFF_TARGET_ROUTE_PATH',
  defaultValue: '',
);
const bool _demoEnableServerBootstrap = bool.fromEnvironment(
  'REVRAG_DEMO_SERVER_BOOTSTRAP',
  defaultValue: true,
);
const int _demoServerBootstrapTimeoutMs = int.fromEnvironment(
  'REVRAG_DEMO_SERVER_BOOTSTRAP_TIMEOUT_MS',
  defaultValue: 6000,
);

/// URL loaded by [WebviewAgentBridgeScreen]. When empty the screen falls back
/// to an in-memory HTML page that only exercises the context bridge. Supply a
/// real RevRag-embed-agent URL here to exercise voice + bridge together.
///
/// Example:
///   flutter run --dart-define=REVRAG_DEMO_WEBVIEW_URL=https://your-site.com
const String _demoWebviewUrl = String.fromEnvironment(
  'REVRAG_DEMO_WEBVIEW_URL',
  defaultValue: '',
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
  static const String webviewBridge = '/webview-bridge';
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
    'webview_bridge': DemoRoutes.webviewBridge,
  };

  String get embedFlowName => _demoFlowName;
  String get embedAppUserId => _demoAppUserId;

  bool hasRouteId(String id) => _idToPath.containsKey(id);

  String pathForId(String id) {
    final path = _idToPath[id];
    if (path == null) {
      throw StateError('Unknown route id "$id"');
    }
    return path;
  }

  String captureLabelForId(String id) => _captureLabelForPath(pathForId(id));

  String resolveWebviewRoutePath({
    Iterable<String>? declaredRoutes,
    String? currentRoute,
  }) {
    final declared = (declaredRoutes ?? _idToPath.values).toSet();
    final normalizedOverride = _demoWebviewRoutePathOverride.trim();
    if (normalizedOverride.isNotEmpty && declared.contains(normalizedOverride)) {
      return normalizedOverride;
    }
    for (final path in declared) {
      if (_isWebviewLikeRoute(path)) {
        return path;
      }
    }
    if (currentRoute != null &&
        currentRoute.trim().isNotEmpty &&
        declared.contains(currentRoute.trim())) {
      return currentRoute.trim();
    }
    return resolveInitialRoutePath(declared);
  }

  String resolveNativeHandoffTargetRoutePath({
    Iterable<String>? declaredRoutes,
    String? currentRoute,
  }) {
    final declared = (declaredRoutes ?? _idToPath.values).toSet();
    final normalizedOverride = _demoNativeHandoffTargetRoutePathOverride.trim();
    if (normalizedOverride.isNotEmpty && declared.contains(normalizedOverride)) {
      return normalizedOverride;
    }

    final sanitizedCurrent = currentRoute?.trim();
    final candidates = declared.where((path) => !_isWebviewLikeRoute(path));
    final ranked = candidates.toList()
      ..sort((a, b) => _nativeRoutePriority(a).compareTo(_nativeRoutePriority(b)));

    if (ranked.isNotEmpty) {
      for (final candidate in ranked) {
        if (sanitizedCurrent == null || sanitizedCurrent.isEmpty) {
          return candidate;
        }
        if (candidate != sanitizedCurrent) {
          return candidate;
        }
      }
      return ranked.first;
    }

    if (sanitizedCurrent != null &&
        sanitizedCurrent.isNotEmpty &&
        declared.contains(sanitizedCurrent)) {
      return sanitizedCurrent;
    }

    return resolveInitialRoutePath(declared);
  }

  static bool _isWebviewLikeRoute(String routePath) {
    final value = routePath.trim().toLowerCase();
    return value.contains('webview') || value.contains('browser');
  }

  static int _nativeRoutePriority(String routePath) {
    final value = routePath.trim().toLowerCase();
    if (value.contains('analytics')) return 0;
    if (value.contains('dashboard')) return 1;
    if (value.contains('home')) return 2;
    if (value.contains('welcome')) return 3;
    return 4;
  }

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

String _currentRouteOrFallback(BuildContext context, String fallback) {
  final route = ModalRoute.of(context)?.settings.name;
  if (route == null || route.trim().isEmpty) {
    return fallback;
  }
  return route.trim();
}

String _captureLabelForPath(String path) {
  final cleaned = path
      .trim()
      .replaceAll('/', '_')
      .replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_|_$'), '');
  return cleaned.isEmpty ? 'SCREEN' : '${cleaned.toUpperCase()}_SCREEN';
}

class AgentHandoffController extends ChangeNotifier {
  Map<String, dynamic>? _latestFromNative;
  Map<String, dynamic>? _latestFromWeb;
  Map<String, dynamic>? _pendingForWeb;

  Map<String, dynamic>? get latestFromNative => _latestFromNative;
  Map<String, dynamic>? get latestFromWeb => _latestFromWeb;

  void transferFromNative(Map<String, dynamic> payload) {
    _latestFromNative = payload;
    _pendingForWeb = payload;
    notifyListeners();
  }

  void transferFromWeb(Map<String, dynamic> payload) {
    _latestFromWeb = payload;
    notifyListeners();
  }

  Map<String, dynamic>? consumePendingForWeb() {
    final payload = _pendingForWeb;
    _pendingForWeb = null;
    return payload;
  }
}

class ServerBootstrapSnapshot {
  final DateTime fetchedAt;
  final List<String> discoveredRoutes;
  final List<Map<String, String>> discoveredEdges;
  final List<String> manualRoutes;
  final List<Map<String, String>> manualEdges;
  final String source;

  const ServerBootstrapSnapshot({
    required this.fetchedAt,
    required this.discoveredRoutes,
    required this.discoveredEdges,
    required this.manualRoutes,
    required this.manualEdges,
    required this.source,
  });

  int get discoveredRouteCount => discoveredRoutes.length;
  int get manualRouteCount => manualRoutes.length;
  int get discoveredEdgeCount => discoveredEdges.length;
  int get manualEdgeCount => manualEdges.length;

  Iterable<String> get prioritizedRoutes sync* {
    for (final route in manualRoutes) {
      yield route;
    }
    for (final route in discoveredRoutes) {
      if (!manualRoutes.contains(route)) {
        yield route;
      }
    }
  }
}

class ServerBootstrapResult {
  final bool enabled;
  final ServerBootstrapSnapshot? snapshot;
  final String? error;
  final Duration elapsed;

  const ServerBootstrapResult({
    required this.enabled,
    required this.snapshot,
    required this.error,
    required this.elapsed,
  });

  bool get isReady => snapshot != null;

  String toDebugLabel() {
    if (!enabled) {
      return 'disabled';
    }
    if (snapshot != null) {
      return 'ok routes(d=${snapshot!.discoveredRouteCount}, m=${snapshot!.manualRouteCount})';
    }
    return 'failed';
  }
}

Future<ServerBootstrapResult> _loadServerBootstrapData({
  required String embedUrl,
  required MonitoringRouteConfig routeConfig,
}) async {
  final startedAt = DateTime.now();
  if (!_demoEnableServerBootstrap) {
    return ServerBootstrapResult(
      enabled: false,
      snapshot: null,
      error: null,
      elapsed: Duration.zero,
    );
  }

  final baseUrl = embedUrl.trim();
  if (baseUrl.isEmpty) {
    return ServerBootstrapResult(
      enabled: true,
      snapshot: null,
      error: 'embed_url_missing',
      elapsed: DateTime.now().difference(startedAt),
    );
  }

  final client = HttpClient();
  client.connectionTimeout = Duration(milliseconds: _demoServerBootstrapTimeoutMs);
  try {
    final discovered = await _fetchRouteCatalogRows(
      client: client,
      baseUrl: baseUrl,
      appUserId: routeConfig.embedAppUserId,
      flowName: routeConfig.embedFlowName,
      catalogKind: 'discovered',
    );
    final manual = await _fetchRouteCatalogRows(
      client: client,
      baseUrl: baseUrl,
      appUserId: routeConfig.embedAppUserId,
      flowName: routeConfig.embedFlowName,
      catalogKind: 'manual',
    );

    final discoveredParsed = _parseCatalogRows(discovered);
    final manualParsed = _parseCatalogRows(manual);
    return ServerBootstrapResult(
      enabled: true,
      snapshot: ServerBootstrapSnapshot(
        fetchedAt: DateTime.now(),
        discoveredRoutes: discoveredParsed.$1,
        discoveredEdges: discoveredParsed.$2,
        manualRoutes: manualParsed.$1,
        manualEdges: manualParsed.$2,
        source: baseUrl,
      ),
      error: null,
      elapsed: DateTime.now().difference(startedAt),
    );
  } catch (e) {
    return ServerBootstrapResult(
      enabled: true,
      snapshot: null,
      error: e.toString(),
      elapsed: DateTime.now().difference(startedAt),
    );
  } finally {
    client.close(force: true);
  }
}

Future<List<dynamic>> _fetchRouteCatalogRows({
  required HttpClient client,
  required String baseUrl,
  required String appUserId,
  required String flowName,
  required String catalogKind,
}) async {
  final base = Uri.parse(baseUrl);
  final basePath = base.path.endsWith('/')
      ? base.path.substring(0, base.path.length - 1)
      : base.path;
  final endpointPath = '$basePath/embedded-agent/route-catalog/$appUserId';
  final uri = base.replace(
    path: endpointPath,
    queryParameters: {
      'catalog_kind': catalogKind,
      if (flowName.trim().isNotEmpty) 'flow': flowName.trim(),
    },
  );

  final request = await client
      .getUrl(uri)
      .timeout(Duration(milliseconds: _demoServerBootstrapTimeoutMs));
  request.headers.set('X-Revrag-Embedded-Key', _demoApiKey);
  request.headers.set('Accept', 'application/json');
  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw StateError(
      'bootstrap_request_failed(kind=$catalogKind status=${response.statusCode} body=$body)',
    );
  }
  final decoded = jsonDecode(body);
  if (decoded is List) {
    return decoded;
  }
  return const <dynamic>[];
}

(List<String>, List<Map<String, String>>) _parseCatalogRows(List<dynamic> rows) {
  if (rows.isEmpty) {
    return (const <String>[], const <Map<String, String>>[]);
  }
  final row = rows.firstWhere(
    (item) => item is Map<String, dynamic> || item is Map,
    orElse: () => rows.first,
  );
  if (row is! Map) {
    return (const <String>[], const <Map<String, String>>[]);
  }
  final rawCatalog = row['catalog'];
  if (rawCatalog is! Map) {
    return (const <String>[], const <Map<String, String>>[]);
  }
  final routes = <String>[];
  final rawRoutes = rawCatalog['routes'];
  if (rawRoutes is List) {
    for (final item in rawRoutes) {
      if (item is String && item.trim().isNotEmpty) {
        routes.add(item.trim());
      }
    }
  }
  final edges = <Map<String, String>>[];
  final rawEdges = rawCatalog['route_edges'];
  if (rawEdges is List) {
    for (final item in rawEdges) {
      if (item is! Map) continue;
      final source = item['source'];
      final target = item['target'];
      if (source is String &&
          source.trim().isNotEmpty &&
          target is String &&
          target.trim().isNotEmpty) {
        edges.add({'source': source.trim(), 'target': target.trim()});
      }
    }
  }
  return (routes, edges);
}

class _BootstrapLoadingScreen extends StatelessWidget {
  const _BootstrapLoadingScreen({required this.startedAt});

  final DateTime startedAt;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              const Text(
                'Loading app state from server...',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Preparing initial routes and graph metadata.',
                style: const TextStyle(fontSize: 12, color: Colors.black54),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                'Started: ${startedAt.toIso8601String()}',
                style: const TextStyle(fontSize: 11, color: Colors.black45),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Map<String, dynamic> _buildAgentHandoffPayload({
  required String direction,
  required String source,
  required String target,
  required String triggerRoute,
  Map<String, dynamic>? data,
}) {
  return <String, dynamic>{
    'direction': direction,
    'source': source,
    'target': target,
    'trigger_route': triggerRoute,
    'timestamp': DateTime.now().toIso8601String(),
    'data': data ?? <String, dynamic>{},
  };
}

void _trackAgentHandoff({
  required MonitoringRouteConfig routeConfig,
  required Map<String, dynamic> payload,
}) {
  embedEvent(
    EventKeys.CUSTOM_EVENT,
    CustomEventPayload(
      data: <String, dynamic>{
        'event': 'agent_handoff',
        ...payload,
      },
    ),
    flowName: routeConfig.embedFlowName,
  );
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
        ChangeNotifierProvider(create: (_) => AgentHandoffController()),
      ],
      child: MonitoringDemoApp(embedBaseUrl: resolvedEmbedUrl),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
    final routes = buildMonitoringAppRoutes(routeConfig);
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
    p('webview_bridge'): (_) => const WebviewAgentBridgeScreen(),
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
  final String embedBaseUrl;

  const MonitoringDemoApp({
    super.key,
    required this.embedBaseUrl,
    this.enableEmbedIntegration = true,
  });

  @override
  State<MonitoringDemoApp> createState() => _MonitoringDemoAppState();
}

class _MonitoringDemoAppState extends State<MonitoringDemoApp>
    with WidgetsBindingObserver {
  bool _prefetchScheduled = false;
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  Timer? _sessionEndResetTimer;
  static const Duration _sessionEndResetDelay = Duration(seconds: 25);
  late final Future<ServerBootstrapResult> _bootstrapFuture;
  final DateTime _bootstrapStartAt = DateTime.now();
  ServerBootstrapResult? _bootstrapResult;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrapFuture = _loadServerBootstrapData(
      embedUrl: widget.embedBaseUrl,
      routeConfig: _runtimeRouteConfig,
    );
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
    if (_prefetchScheduled ||
        !_demoPrefetchOtherRouteComponents ||
        (_bootstrapResult?.enabled == true && _bootstrapResult?.isReady != true)) {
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

    final routeConfig =
        Provider.of<MonitoringRouteConfig>(context, listen: false);
    final capture = Provider.of<ScreenCaptureService>(context, listen: false);
    final routes = buildMonitoringAppRoutes(routeConfig);
    final initial = routeConfig.resolveInitialRoutePath();
    final overlay = _navigatorKey.currentState?.overlay;

    for (final entry in routes.entries) {
      final path = entry.key;
      if (path == initial) {
        continue;
      }
      final label =
          routeConfig.pathToCaptureLabel[path] ?? _fallbackScreenLabel(path);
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
    final routeConfig =
        Provider.of<MonitoringRouteConfig>(context, listen: false);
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
    return FutureBuilder<ServerBootstrapResult>(
      future: _bootstrapFuture,
      builder: (context, snapshot) {
        final routeConfig =
            Provider.of<MonitoringRouteConfig>(context, listen: false);
        if (snapshot.connectionState != ConnectionState.done) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            home: _BootstrapLoadingScreen(
              startedAt: _bootstrapStartAt,
            ),
          );
        }

        _bootstrapResult ??= snapshot.data ??
            ServerBootstrapResult(
              enabled: _demoEnableServerBootstrap,
              snapshot: null,
              error: 'bootstrap_unknown_error',
              elapsed: DateTime.now().difference(_bootstrapStartAt),
            );
        final bootstrapResult = _bootstrapResult!;

        final routes = buildMonitoringAppRoutes(routeConfig);
        final fallbackInitial = routeConfig.resolveInitialRoutePath(routes.keys);
        String? bootstrapInitial;
        final serverRoutes = bootstrapResult.snapshot?.prioritizedRoutes;
        if (serverRoutes != null) {
          for (final route in serverRoutes) {
            if (routes.keys.contains(route)) {
              bootstrapInitial = route;
              break;
            }
          }
        }
        final resolvedInitial = bootstrapInitial ?? fallbackInitial;

        final app = Screenshot(
          controller:
              Provider.of<ScreenCaptureService>(context).screenshotController,
          child: MaterialApp(
            navigatorKey: _navigatorKey,
            title: 'RevRag Monitoring Demo',
            debugShowCheckedModeBanner: false,
            navigatorObservers: widget.enableEmbedIntegration
                ? [EmbedNavigatorObserver()]
                : const [],
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
              useMaterial3: true,
            ),
            initialRoute: resolvedInitial,
            routes: routes,
            builder: (context, child) {
              final banner =
                  'bootstrap=${bootstrapResult.toDebugLabel()} elapsed=${bootstrapResult.elapsed.inMilliseconds}ms';
              if (!kDebugMode || banner.isEmpty) {
                return child ?? const SizedBox.shrink();
              }
              return Stack(
                children: [
                  child ?? const SizedBox.shrink(),
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 8,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color.fromRGBO(15, 23, 42, 0.82),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Text(
                            banner,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
        final appWithBootstrap = Provider<ServerBootstrapResult>.value(
          value: bootstrapResult,
          child: app,
        );

        if (!widget.enableEmbedIntegration) return appWithBootstrap;

        return EmbedWidget(
          showEmbedWidget: true,
          showOnAllRoutes: false,
          usePlatformRouteAllowlist: true,
          child: appWithBootstrap,
        );
      },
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
                  const Icon(Icons.security,
                      size: 80, color: Colors.deepPurple),
                  const SizedBox(height: 20),
                  const Text(
                    'Monitoring Active (Silent Mode)',
                    style: TextStyle(fontStyle: FontStyle.italic),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 14),
                  const _BootstrapStatusCard(),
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
                    onPressed: () => Navigator.pushNamed(
                        context, rc.pathForId('tabs_shell')),
                    icon: const Icon(Icons.dashboard_customize_outlined),
                    label: const Text('Open Bottom Tabs Demo'),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: () {
                      final bridge = Provider.of<AgentHandoffController>(
                        context,
                        listen: false,
                      );
                      final sourceRoute = _currentRouteOrFallback(
                        context,
                        rc.resolveInitialRoutePath(),
                      );
                      final webviewTargetRoute = rc.resolveWebviewRoutePath(
                        currentRoute: sourceRoute,
                      );
                      final payload = _buildAgentHandoffPayload(
                        direction: 'native_to_webview',
                        source: sourceRoute,
                        target: webviewTargetRoute,
                        triggerRoute: sourceRoute,
                        data: <String, dynamic>{
                          'reason': 'user_opened_webview_bridge',
                          'requested_agent_mode': 'webview',
                        },
                      );
                      bridge.transferFromNative(payload);
                      _trackAgentHandoff(routeConfig: rc, payload: payload);
                      Navigator.pushNamed(context, webviewTargetRoute);
                    },
                    icon: const Icon(Icons.open_in_browser),
                    label: const Text('POC: Transfer Native → WebView Agent'),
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

class _BootstrapStatusCard extends StatefulWidget {
  const _BootstrapStatusCard();

  @override
  State<_BootstrapStatusCard> createState() => _BootstrapStatusCardState();
}

class _BootstrapStatusCardState extends State<_BootstrapStatusCard> {
  late ServerBootstrapResult _result;
  MonitoringRouteConfig? _routeConfig;
  Timer? _refreshTimer;
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _result = Provider.of<ServerBootstrapResult>(context, listen: false);
      _routeConfig = Provider.of<MonitoringRouteConfig>(context, listen: false);
      _refreshTimer?.cancel();
      _refreshTimer = Timer.periodic(const Duration(seconds: 4), (_) {
        unawaited(_refreshFromServer());
      });
      unawaited(_refreshFromServer());
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshFromServer() async {
    if (!mounted || _isRefreshing || _routeConfig == null) {
      return;
    }
    _isRefreshing = true;
    final source = _result.snapshot?.source ?? _demoEmbedUrl;
    if (source.trim().isEmpty) {
      _isRefreshing = false;
      return;
    }

    final refreshed = await _loadServerBootstrapData(
      embedUrl: source,
      routeConfig: _routeConfig!,
    );
    if (!mounted) {
      _isRefreshing = false;
      return;
    }
    setState(() {
      _result = refreshed;
      _isRefreshing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_routeConfig == null) {
      _result = Provider.of<ServerBootstrapResult>(context, listen: false);
      _routeConfig = Provider.of<MonitoringRouteConfig>(context, listen: false);
    }
    final snap = _result.snapshot;
    final discoveredRoutes = snap?.discoveredRouteCount ?? 0;
    final discoveredEdges = snap?.discoveredEdgeCount ?? 0;
    final manualRoutes = snap?.manualRouteCount ?? 0;
    final manualEdges = snap?.manualEdgeCount ?? 0;
    final status = snap != null
        ? 'Connected'
        : (_result.enabled ? 'Fallback mode' : 'Disabled');
    final source = snap?.source ?? 'n/a';
    final updatedAt = snap?.fetchedAt.toIso8601String() ?? 'n/a';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(99, 102, 241, 0.08),
        border: Border.all(color: const Color.fromRGBO(99, 102, 241, 0.35)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Icon(Icons.cloud_done_outlined, size: 16),
                  const SizedBox(width: 6),
                  Text(
                    'Server bootstrap: $status',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              IconButton(
                onPressed: _isRefreshing ? null : () => _refreshFromServer(),
                icon: _isRefreshing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 1.6),
                      )
                    : const Icon(Icons.refresh, size: 16),
                splashRadius: 14,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Discovered routes: $discoveredRoutes | Discovered edges: $discoveredEdges',
            style: const TextStyle(fontSize: 11),
          ),
          const SizedBox(height: 2),
          Text(
            'Manual routes: $manualRoutes | Manual edges: $manualEdges',
            style: const TextStyle(fontSize: 11),
          ),
          if (_result.error != null && _result.error!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Error: ${_result.error}',
              style: const TextStyle(
                fontSize: 11,
                color: Color.fromRGBO(185, 28, 28, 1),
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'Source: $source',
            style: const TextStyle(fontSize: 10, color: Colors.black54),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            'Updated: $updatedAt',
            style: const TextStyle(fontSize: 10, color: Colors.black45),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// WebView screen implemented per the RevRag Flutter WebView guide:
///   https://docs.revrag.ai/embed/web-view-integration/flutter
///
/// Two jobs:
///   1. Host the RevRag-embed-agent website in a [InAppWebView] and delegate
///      the microphone permission so voice works inside the page (matches the
///      docs verbatim: flutter_inappwebview + permission_handler +
///      onPermissionRequest).
///   2. Run the bidirectional context bridge we layered on top of that: native
///      → webview payloads get injected via `evaluateJavascript`; webview →
///      native payloads arrive through the `NativeBridge` handler. A small JS
///      shim exposes `window.NativeBridge.postMessage(...)` so pages written
///      for other SDKs (webview_flutter style) keep working.
class WebviewAgentBridgeScreen extends StatefulWidget {
  const WebviewAgentBridgeScreen({super.key});

  @override
  State<WebviewAgentBridgeScreen> createState() =>
      _WebviewAgentBridgeScreenState();
}

class _WebviewAgentBridgeScreenState extends State<WebviewAgentBridgeScreen> {
  InAppWebViewController? _controller;
  AgentHandoffController? _bridge;
  MonitoringRouteConfig? _routeConfig;

  bool _micRequested = false;
  bool _micGranted = false;
  bool _micPermanentlyDenied = false;
  bool _webReady = false;
  bool _isLoading = true;
  String _status = 'WebView bridge initializing…';

  static const String _initialDataBaseUrl = 'https://bridge.revrag.ai';

  /// Shim so pages authored against the old `webview_flutter` example
  /// (which uses `window.NativeBridge.postMessage`) still work under
  /// `flutter_inappwebview`, which expects `callHandler('NativeBridge', ...)`.
  static const String _nativeBridgeShim = '''
    (function() {
      if (window.NativeBridge && window.NativeBridge.__revragShim) return;
      window.NativeBridge = {
        __revragShim: true,
        postMessage: function(msg) {
          try {
            var payload = typeof msg === 'string' ? JSON.parse(msg) : msg;
            if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
              window.flutter_inappwebview.callHandler('NativeBridge', payload);
            } else {
              console.warn('[RevRag] NativeBridge handler unavailable');
            }
          } catch (e) {
            console.error('[RevRag] NativeBridge shim failed', e);
          }
        }
      };
    })();
  ''';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_ensureMicrophonePermission());
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeConfig ??= Provider.of<MonitoringRouteConfig>(context, listen: false);
    final bridge = Provider.of<AgentHandoffController>(context, listen: false);
    if (_bridge != bridge) {
      _bridge?.removeListener(_onBridgeChanged);
      _bridge = bridge;
      _bridge?.addListener(_onBridgeChanged);
    }
  }

  @override
  void dispose() {
    _bridge?.removeListener(_onBridgeChanged);
    super.dispose();
  }

  // ── Microphone permission flow (per docs.revrag.ai/Flutter WebView guide) ──

  Future<void> _ensureMicrophonePermission() async {
    try {
      var status = await Permission.microphone.status;
      if (status.isDenied) {
        status = await Permission.microphone.request();
      }
      if (!mounted) return;
      setState(() {
        _micRequested = true;
        _micGranted = status.isGranted;
        _micPermanentlyDenied = status.isPermanentlyDenied;
        _status = _micGranted
            ? 'Microphone granted. Loading web agent…'
            : 'Microphone permission denied. Voice features disabled.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _micRequested = true;
        _micGranted = false;
        _status = 'Microphone permission request failed: $e';
      });
    }
  }

  Future<PermissionResponse?> _handleWebviewPermissionRequest(
    InAppWebViewController controller,
    PermissionRequest request,
  ) async {
    if (!request.resources.contains(PermissionResourceType.MICROPHONE)) {
      return PermissionResponse(
        resources: request.resources,
        action: PermissionResponseAction.DENY,
      );
    }

    var status = await Permission.microphone.status;
    if (status.isDenied) {
      status = await Permission.microphone.request();
    }
    if (status.isGranted) {
      if (mounted && !_micGranted) {
        setState(() {
          _micGranted = true;
          _micPermanentlyDenied = false;
        });
      }
      return PermissionResponse(
        resources: request.resources,
        action: PermissionResponseAction.GRANT,
      );
    }

    if (mounted) {
      setState(() {
        _micGranted = false;
        _micPermanentlyDenied = status.isPermanentlyDenied;
        _status =
            'WebView requested microphone but permission is ${status.toString().split('.').last}.';
      });
    }
    return PermissionResponse(
      resources: request.resources,
      action: PermissionResponseAction.DENY,
    );
  }

  // ── Context bridge helpers ────────────────────────────────────────────────

  void _onBridgeChanged() {
    unawaited(_pushPendingNativeTransferToWeb());
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _pushPendingNativeTransferToWeb() async {
    final controller = _controller;
    if (!_webReady || _bridge == null || controller == null) {
      return;
    }
    final payload = _bridge!.consumePendingForWeb();
    if (payload == null) {
      return;
    }
    final encoded = jsonEncode(payload);
    try {
      await controller.evaluateJavascript(source: '''
        (function() {
          try {
            var detail = $encoded;
            if (typeof window.onNativeTransfer === 'function') {
              window.onNativeTransfer(detail);
            }
            window.dispatchEvent(new CustomEvent('revrag:bridge', { detail: detail }));
          } catch (e) {
            console.error('[RevRag] onNativeTransfer failed', e);
          }
        })();
      ''');
      if (mounted) {
        setState(() {
          _status = 'Native → WebView transfer delivered.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _status = 'Failed to inject native transfer: $e';
        });
      }
    }
  }

  void _handleWebMessage(dynamic args) {
    try {
      final raw = args is List && args.isNotEmpty ? args.first : args;
      Map<String, dynamic> decoded;
      if (raw is Map) {
        decoded = Map<String, dynamic>.from(raw);
      } else if (raw is String && raw.isNotEmpty) {
        final parsed = jsonDecode(raw);
        if (parsed is! Map) return;
        decoded = Map<String, dynamic>.from(parsed);
      } else {
        return;
      }

      final action = decoded['action']?.toString();
      if (action != 'transferToNativeAgent') {
        return;
      }
      final payload = Map<String, dynamic>.from(
        (decoded['payload'] as Map?) ?? <String, dynamic>{},
      );

      final rc = _routeConfig ??
          Provider.of<MonitoringRouteConfig>(context, listen: false);
      final bridge = _bridge ??
          Provider.of<AgentHandoffController>(context, listen: false);

      final handoffPayload = _buildAgentHandoffPayload(
        direction: 'webview_to_native',
        source: rc.resolveWebviewRoutePath(
          currentRoute: _currentRouteOrFallback(
            context,
            rc.resolveInitialRoutePath(),
          ),
        ),
        target: rc.resolveNativeHandoffTargetRoutePath(
          currentRoute: _currentRouteOrFallback(
            context,
            rc.resolveInitialRoutePath(),
          ),
        ),
        triggerRoute: _currentRouteOrFallback(
          context,
          rc.resolveWebviewRoutePath(),
        ),
        data: payload,
      );
      bridge.transferFromWeb(handoffPayload);
      _trackAgentHandoff(routeConfig: rc, payload: handoffPayload);

      if (mounted) {
        setState(() {
          _status = 'WebView → Native transfer received.';
        });
      }

      Navigator.pushNamed(
        context,
        rc.resolveNativeHandoffTargetRoutePath(
          currentRoute: _currentRouteOrFallback(
            context,
            rc.resolveInitialRoutePath(),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _status = 'Invalid WebView bridge payload: $e';
        });
      }
    }
  }

  // ── In-memory demo page (used when no REVRAG_DEMO_WEBVIEW_URL is set) ─────

  String _buildBridgeHtml() {
    return '''
<!doctype html>
<html>
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <style>
      body { font-family: -apple-system, system-ui, sans-serif; margin: 16px; }
      button { margin: 6px 0; padding: 10px 14px; border-radius: 8px; border: 0; background: #4f46e5; color: #fff; }
      .card { border: 1px solid #e5e7eb; border-radius: 10px; padding: 12px; margin-top: 12px; }
      code { white-space: pre-wrap; word-break: break-word; }
    </style>
  </head>
  <body>
    <h3>WebView ↔ Native Agent Bridge (POC)</h3>
    <p>Set <code>REVRAG_DEMO_WEBVIEW_URL</code> at run time to load a real
       RevRag embed-agent page instead of this stub.</p>
    <button onclick="transferToNative()">Transfer WebView → Native Agent</button>
    <button onclick="requestMicrophone()">Test microphone access</button>
    <div class="card">
      <strong>Last native payload delivered to WebView:</strong>
      <code id="nativePayload">none</code>
    </div>
    <script>
      function transferToNative() {
        var message = {
          action: 'transferToNativeAgent',
          payload: {
            requested_agent_mode: 'native',
            reason: 'webview_user_request',
            context_hint: 'continue from webview'
          }
        };
        window.NativeBridge.postMessage(JSON.stringify(message));
      }
      function requestMicrophone() {
        if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
          document.getElementById('nativePayload').textContent =
              'getUserMedia unavailable in this WebView.';
          return;
        }
        navigator.mediaDevices.getUserMedia({ audio: true })
          .then(function() {
            document.getElementById('nativePayload').textContent =
                'Microphone granted to WebView page.';
          })
          .catch(function(err) {
            document.getElementById('nativePayload').textContent =
                'Microphone denied: ' + err;
          });
      }
      window.onNativeTransfer = function(payload) {
        var el = document.getElementById('nativePayload');
        el.textContent = JSON.stringify(payload, null, 2);
      };
      window.addEventListener('revrag:bridge', function(event) {
        var el = document.getElementById('nativePayload');
        el.textContent = JSON.stringify(event.detail, null, 2);
      });
    </script>
  </body>
</html>
''';
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
    final bridge = Provider.of<AgentHandoffController>(context);

    return ScreenMonitor(
      screenName: rc.captureLabelForId('webview_bridge'),
      child: Scaffold(
        appBar: AppBar(title: const Text('WebView Agent Bridge')),
        body: Column(
          children: [
            _buildStatusBanner(),
            Expanded(child: _buildBody()),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              color: const Color(0xFFF1F5F9),
              child: Text(
                'Latest Web→Native payload: ${bridge.latestFromWeb ?? {}}',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBanner() {
    final color = !_micGranted
        ? const Color(0xFFFFF7ED)
        : (_isLoading ? const Color(0xFFF8FAFC) : const Color(0xFFECFDF5));
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      color: color,
      child: Row(
        children: [
          Icon(
            _micGranted ? Icons.mic : Icons.mic_off,
            size: 16,
            color: _micGranted ? Colors.green.shade700 : Colors.orange.shade700,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _status,
              style: const TextStyle(fontSize: 12, color: Colors.black87),
            ),
          ),
          if (_micPermanentlyDenied)
            TextButton(
              onPressed: () => openAppSettings(),
              child: const Text('Open settings'),
            ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (!_micRequested) {
      return const Center(child: CircularProgressIndicator());
    }

    final settings = InAppWebViewSettings(
      javaScriptEnabled: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      allowsAirPlayForMediaPlayback: true,
      allowsPictureInPictureMediaPlayback: true,
      useHybridComposition: true,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
      allowFileAccess: true,
      allowContentAccess: true,
      transparentBackground: true,
    );

    final webview = InAppWebView(
      initialUrlRequest: _demoWebviewUrl.isNotEmpty
          ? URLRequest(url: WebUri(_demoWebviewUrl))
          : null,
      initialData: _demoWebviewUrl.isEmpty
          ? InAppWebViewInitialData(
              data: _buildBridgeHtml(),
              mimeType: 'text/html',
              encoding: 'utf-8',
              baseUrl: WebUri(_initialDataBaseUrl),
            )
          : null,
      initialUserScripts: UnmodifiableListView<UserScript>([
        UserScript(
          source: _nativeBridgeShim,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
      ]),
      initialSettings: settings,
      onWebViewCreated: (controller) {
        _controller = controller;
        controller.addJavaScriptHandler(
          handlerName: 'NativeBridge',
          callback: (args) {
            _handleWebMessage(args);
            return {'ok': true};
          },
        );
      },
      onPermissionRequest: (controller, request) =>
          _handleWebviewPermissionRequest(controller, request),
      onLoadStart: (controller, url) {
        if (mounted) {
          setState(() {
            _isLoading = true;
          });
        }
      },
      onLoadStop: (controller, url) async {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _webReady = true;
            _status = 'WebView loaded: ${url ?? 'local bridge page'}';
          });
        }
        await _pushPendingNativeTransferToWeb();
      },
      onReceivedError: (controller, request, error) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _status = 'WebView error: ${error.description}';
          });
        }
      },
      onConsoleMessage: (controller, msg) {
        debugPrint('[WebView:${msg.messageLevel}] ${msg.message}');
      },
    );

    return Stack(
      children: [
        webview,
        if (_isLoading)
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(minHeight: 2),
          ),
      ],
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
          final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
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
                  onPressed: () => Navigator.pushNamedAndRemoveUntil(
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
          final rc = Provider.of<MonitoringRouteConfig>(context, listen: false);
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
    final handoff = Provider.of<AgentHandoffController>(context);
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
              if (handoff.latestFromWeb != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFBFDBFE)),
                  ),
                  child: Text(
                    'WebView → Native transfer context: ${handoff.latestFromWeb}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              SwitchListTile(
                title: const Text('Show only critical anomalies'),
                subtitle:
                    const Text('Filters the cards to high-priority items'),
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
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      final bridge = Provider.of<AgentHandoffController>(
                        context,
                        listen: false,
                      );
                      final sourceRoute = _currentRouteOrFallback(
                        context,
                        rc.resolveNativeHandoffTargetRoutePath(),
                      );
                      final webviewTargetRoute = rc.resolveWebviewRoutePath(
                        currentRoute: sourceRoute,
                      );
                      final payload = _buildAgentHandoffPayload(
                        direction: 'native_to_webview',
                        source: sourceRoute,
                        target: webviewTargetRoute,
                        triggerRoute: sourceRoute,
                        data: <String, dynamic>{
                          'reason': 'analytics_follow_up',
                          'requested_agent_mode': 'webview',
                        },
                      );
                      bridge.transferFromNative(payload);
                      _trackAgentHandoff(routeConfig: rc, payload: payload);
                      Navigator.pushNamed(context, webviewTargetRoute);
                    },
                    child: const Text('Transfer Native → WebView'),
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
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
              onChanged: (value) =>
                  setState(() => _confidenceThreshold = value),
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
