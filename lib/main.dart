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
const String _demoFlowName = 'monitoring_demo';
const String _demoStartRoute = String.fromEnvironment(
  'REVRAG_DEMO_START_ROUTE',
  defaultValue: '/welcome',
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
  final routes = _buildAppRoutes();
  EmbedConfigService().setAppUserId('revrag_monitoring_demo_user');
  final resolvedEmbedUrl = await _resolveDemoEmbedUrl();
  embedInitialize(
    _demoApiKey,
    flowName: _demoFlowName,
    embedUrl: resolvedEmbedUrl,
  );
  _SnapshotNetworkDebugController.initialize();
  runApp(
    ChangeNotifierProvider(
      create: (_) => ScreenCaptureService(),
      child: const MonitoringDemoApp(),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      EmbedRouteManager().registerDeclaredRoutes(
        routes.keys,
        flowName: _demoFlowName,
      ),
    );
    embedEvent(
      EventKeys.USER_DATA,
      const UserEventPayload(
        app_user_id: 'revrag_monitoring_demo_user',
        data: {
          'name': 'Monitoring Demo User',
          'screen': 'welcome',
          'flow': _demoFlowName,
        },
      ),
      flowName: _demoFlowName,
    );
  });
}

Map<String, WidgetBuilder> _buildAppRoutes() {
  return <String, WidgetBuilder>{
    WelcomeScreen.routeName: (_) => const WelcomeScreen(),
    FormScreen.routeName: (_) => const FormScreen(),
    BannerScreen.routeName: (_) => const BannerScreen(),
    PaymentCheckoutScreen.routeName: (_) => const PaymentCheckoutScreen(),
    FormSubmitSuccessScreen.routeName: (_) => const FormSubmitSuccessScreen(),
  };
}

String _resolveInitialRoute(Map<String, WidgetBuilder> routes) {
  if (routes.containsKey(_demoStartRoute)) {
    return _demoStartRoute;
  }

  return routes.keys.isNotEmpty ? routes.keys.first : WelcomeScreen.routeName;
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

class MonitoringDemoApp extends StatelessWidget {
  final bool enableEmbedIntegration;

  const MonitoringDemoApp({super.key, this.enableEmbedIntegration = true});

  @override
  Widget build(BuildContext context) {
    final routes = _buildAppRoutes();
    final app = Screenshot(
      controller:
          Provider.of<ScreenCaptureService>(context).screenshotController,
      child: MaterialApp(
        title: 'RevRag Monitoring Demo',
        debugShowCheckedModeBanner: false,
        navigatorObservers:
            enableEmbedIntegration ? [EmbedNavigatorObserver()] : const [],
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
          useMaterial3: true,
        ),
        initialRoute: _resolveInitialRoute(routes),
        routes: routes,
      ),
    );

    if (!enableEmbedIntegration) return app;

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
  static const String routeName = '/welcome';

  @override
  Widget build(BuildContext context) {
    return ScreenMonitor(
      screenName: 'WELCOME_SCREEN',
      child: Scaffold(
        appBar: AppBar(
          title: const Text('RevRag Welcome'),
          backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        ),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.security, size: 80, color: Colors.deepPurple),
              const SizedBox(height: 20),
              const Text(
                'Monitoring Active (Silent Mode)',
                style: TextStyle(fontStyle: FontStyle.italic),
              ),
              const SizedBox(height: 40),
              ElevatedButton(
                onPressed: () =>
                    Navigator.pushNamed(context, FormScreen.routeName),
                child: const Text('Go to Registration Form'),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: () =>
                    Navigator.pushNamed(context, BannerScreen.routeName),
                child: const Text('View Content Banner'),
              ),
              const SizedBox(height: 10),
              FilledButton.tonal(
                onPressed: () => Navigator.pushNamed(
                    context, PaymentCheckoutScreen.routeName),
                child: const Text('💳 Checkout & Payment'),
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

// ── Form Screen ───────────────────────────────────────────────────────────────

class FormScreen extends StatefulWidget {
  const FormScreen({super.key});
  static const String routeName = '/form';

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
          Provider.of<ScreenCaptureService>(context, listen: false)
              .captureOnLanding(context, 'FORM_SCREEN');
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ScreenMonitor(
      screenName: 'FORM_SCREEN',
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
  static const String routeName = '/form-submit-success';

  @override
  Widget build(BuildContext context) {
    return ScreenMonitor(
      screenName: 'FORM_SUBMIT_SUCCESS_SCREEN',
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
                    WelcomeScreen.routeName,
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
  static const String routeName = '/banner';

  @override
  Widget build(BuildContext context) {
    return ScreenMonitor(
      screenName: 'BANNER_SCREEN',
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
  static const String routeName = '/checkout';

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
          Provider.of<ScreenCaptureService>(context, listen: false)
              .captureOnLanding(context, 'PAYMENT_SCREEN');
        });
      },
    );
  }

  Future<void> _openSubmitSuccessScreen() async {
    if (!mounted) return;
    try {
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute(
          builder: (_) => const FormSubmitSuccessScreen(),
          settings: const RouteSettings(name: FormSubmitSuccessScreen.routeName),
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
    return ScreenMonitor(
      screenName: 'PAYMENT_SCREEN',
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
