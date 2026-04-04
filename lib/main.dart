import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:screenshot/screenshot.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:embed_flutter/embed_flutter.dart';

const String _demoApiKey = String.fromEnvironment(
  'REVRAG_EMBED_API_KEY',
  defaultValue: 'key_embed_revrag_test_key',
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

void _logDemo(String message) {
  debugPrint('[MONITOR] $message');
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  embedInitialize(_demoApiKey, flowName: _demoFlowName);
  runApp(
    ChangeNotifierProvider(
      create: (context) => StructureProvider(),
      child: const MonitoringDemoApp(),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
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
    _logDemo('USER_DATA sent for demo activation');
  });
}

// --- STATE MANAGEMENT & MONITORING LOGIC ---

class StructureProvider extends ChangeNotifier {
  StructureProvider({
    this.enableScreenshotCapture = true,
    this.enableTreeLogging = true,
  });

  final ScreenshotController screenshotController = ScreenshotController();
  final bool enableScreenshotCapture;
  final bool enableTreeLogging;
  String? lastScreenshotPath;
  String? lastScreenName;
  String? lastWidgetTree;
  String? lastSnapshotReason;
  DateTime? lastSnapshotAt;
  int snapshotCount = 0;

  bool _captureInProgress = false;
  final List<_CaptureRequest> _captureQueue = [];

  static const Duration _burstDelay = Duration(milliseconds: 120);

  int get pendingCaptureCount => _captureQueue.length + (_captureInProgress ? 1 : 0);

  // 1. Recursive Widget Tree Logger
  void logWidgetTree(
    Element element, {
    String? screenName,
    String? reason,
  }) {
    if (!enableTreeLogging) {
      return;
    }

    final StringBuffer widgetTree = StringBuffer();
    _walk(element, 0, widgetTree);
    final tree = widgetTree.toString();
    lastScreenName = screenName;
    lastWidgetTree = tree;
    lastSnapshotReason = reason;

    final title = StringBuffer('--- WIDGET TREE START');
    if (screenName != null) {
      title.write(' ($screenName');
      if (reason != null) {
        title.write(' | $reason');
      }
      title.write(')');
    } else if (reason != null) {
      title.write(' ($reason)');
    }
    title.write(' ---');

    debugPrint(title.toString());
    debugPrint(tree);
    debugPrint('--- WIDGET TREE END${screenName != null ? " ($screenName)" : ""} ---');
  }

  void _walk(Element element, int depth, StringBuffer widgetTree) {
    widgetTree.write('${'  ' * depth}- Widget: ${element.widget.runtimeType.toString()}');
    
    // Capture Text Content
    if (element.widget is Text) {
      widgetTree.write(' ("${(element.widget as Text).data}")');
    } else if (element.widget is EditableText) {
      // This captures values inside TextFields/TextFormFields
      widgetTree.write(' [Value: "${(element.widget as EditableText).controller.text}"]');
    }
    
    widgetTree.write('\n');
    element.visitChildren((child) => _walk(child, depth + 1, widgetTree));
  }

  // 2. Silent Screenshot Logic
  void requestActivitySnapshot({
    required String screenName,
    required String reason,
  }) {
    if (!enableTreeLogging && !enableScreenshotCapture) {
      return;
    }

    lastScreenName = screenName;
    lastSnapshotReason = reason;
    notifyListeners();

    _captureQueue.add(
      _CaptureRequest(
        screenName: screenName,
        reason: reason,
      ),
    );
    _drainCaptureQueue();
  }

  void _drainCaptureQueue() {
    if (_captureInProgress || _captureQueue.isEmpty) {
      return;
    }

    _captureInProgress = true;
    final request = _captureQueue.removeAt(0);
    Timer(_burstDelay, () async {
      try {
        await captureTreeAndScreenshot(
          screenName: request.screenName,
          reason: request.reason,
        );
      } finally {
        _captureInProgress = false;
        _drainCaptureQueue();
      }
    });
  }

  Future<void> captureTreeAndScreenshot({
    required String screenName,
    required String reason,
  }) async {
    try {
      final root = WidgetsBinding.instance.rootElement;
      if (root == null) {
        return;
      }

      logWidgetTree(root, screenName: screenName, reason: reason);

      final snapshotPath = await captureScreenSilently(
        screenName,
        reason: reason,
      );
      final tree = lastWidgetTree;
      if (tree == null) {
        return;
      }

      embedEvent(
        EventKeys.WIDGET_TREE_SNAPSHOT,
        WidgetTreeSnapshotEventPayload(
          screen_name: screenName,
          widget_tree: tree,
          screenshot_path: snapshotPath,
        ),
        flowName: _demoFlowName,
      );
      _logDemo('Widget tree snapshot sent for $screenName ($reason)');

      snapshotCount += 1;
      lastScreenName = screenName;
      lastSnapshotReason = reason;
      lastSnapshotAt = DateTime.now();
      notifyListeners();
    } catch (e) {
      _logDemo('Snapshot error for $screenName ($reason): $e');
    }
  }

  Future<String?> captureScreenSilently(
    String screenName, {
    required String reason,
  }) async {
    if (!enableScreenshotCapture) {
      _logDemo('Screenshot capture skipped in this environment for $screenName ($reason)');
      return null;
    }

    try {
      if (kIsWeb) {
        _logDemo('Screenshot captured for $screenName (Web simulation, $reason)');
        return null;
      }

      final directory = await getApplicationDocumentsDirectory();
      final String fileName = 'snapshot_${screenName}_${DateTime.now().millisecondsSinceEpoch}.png';
      final String filePath = p.join(directory.path, fileName);

      await screenshotController.captureAndSave(
        directory.path,
        fileName: fileName,
      );
      lastScreenshotPath = filePath;
      lastScreenName = screenName;
      lastSnapshotReason = reason;
      notifyListeners();
      _logDemo('Screenshot saved: $filePath');
      return filePath;
    } catch (e) {
      _logDemo('Screenshot error: $e');
      return null;
    }
  }
}

class _CaptureRequest {
  final String screenName;
  final String reason;

  _CaptureRequest({
    required this.screenName,
    required this.reason,
  });
}

class DebugScreenshotStatus extends StatelessWidget {
  const DebugScreenshotStatus({super.key});

  @override
  Widget build(BuildContext context) {
    if (!kDebugMode) {
      return const SizedBox.shrink();
    }

    return Consumer<StructureProvider>(
      builder: (context, provider, _) {
        final String? path = provider.lastScreenshotPath;
        if (path == null) {
          return const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              'Latest snapshot: pending',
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
              const Text(
                'Latest snapshot saved locally',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                provider.lastScreenName == null
                    ? 'Screen: pending'
                    : 'Screen: ${provider.lastScreenName}',
                style: const TextStyle(fontSize: 11, color: Colors.black54),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                provider.lastSnapshotReason == null
                    ? 'Reason: pending'
                    : 'Reason: ${provider.lastSnapshotReason}',
                style: const TextStyle(fontSize: 11, color: Colors.black54),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                provider.lastSnapshotAt == null
                    ? 'Snapshots captured: ${provider.snapshotCount}'
                    : 'Snapshots captured: ${provider.snapshotCount} at ${provider.lastSnapshotAt}',
                style: const TextStyle(fontSize: 11, color: Colors.black54),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                path,
                style: const TextStyle(fontSize: 11, color: Colors.black54),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: path));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Snapshot path copied to clipboard')),
                    );
                  }
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy path'),
              ),
            ],
          ),
        );
      },
    );
  }
}

// --- MONITORING WRAPPER WIDGET ---

class ScreenMonitor extends StatefulWidget {
  final Widget child;
  final String screenName;

  const ScreenMonitor({super.key, required this.child, required this.screenName});

  @override
  State<ScreenMonitor> createState() => _ScreenMonitorState();
}

class _ScreenMonitorState extends State<ScreenMonitor> {
  Timer? _heartbeatTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = Provider.of<StructureProvider>(context, listen: false);
      if (!provider.enableTreeLogging && !provider.enableScreenshotCapture) {
        return;
      }

      provider.captureTreeAndScreenshot(
        screenName: widget.screenName,
        reason: 'screen_entry',
      );

      _heartbeatTimer?.cancel();
      _heartbeatTimer = Timer.periodic(const Duration(seconds: 8), (_) {
        if (!mounted) {
          return;
        }
        provider.captureTreeAndScreenshot(
          screenName: widget.screenName,
          reason: 'heartbeat',
        );
      });
    });
  }

  @override
  void dispose() {
    _heartbeatTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollUpdateNotification ||
            notification is OverscrollNotification ||
            notification is UserScrollNotification) {
          final provider = Provider.of<StructureProvider>(context, listen: false);
          if (provider.enableTreeLogging || provider.enableScreenshotCapture) {
            provider.requestActivitySnapshot(
              screenName: widget.screenName,
              reason: 'scroll_${notification.runtimeType}',
            );
          }
        }
        return false;
      },
      child: widget.child,
    );
  }
}

// --- APPLICATION BASE ---

class MonitoringDemoApp extends StatelessWidget {
  final bool enableEmbedIntegration;

  const MonitoringDemoApp({super.key, this.enableEmbedIntegration = true});

  @override
  Widget build(BuildContext context) {
    final app = Screenshot(
      controller: Provider.of<StructureProvider>(context).screenshotController,
      child: MaterialApp(
        title: 'RevRag Monitoring Demo',
        debugShowCheckedModeBanner: false,
        navigatorObservers: enableEmbedIntegration ? [EmbedNavigatorObserver()] : const [],
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
          useMaterial3: true,
        ),
        initialRoute: _demoStartRoute,
        routes: {
          WelcomeScreen.routeName: (_) => const WelcomeScreen(),
          FormScreen.routeName: (_) => const FormScreen(),
          BannerScreen.routeName: (_) => const BannerScreen(),
          PaymentCheckoutScreen.routeName: (_) => const PaymentCheckoutScreen(),
        },
      ),
    );

    if (!enableEmbedIntegration) {
      return app;
    }

    return EmbedWidget(
      showEmbedWidget: true,
      showOnAllRoutes: true,
      child: app,
    );
  }
}

// --- SCREENS IMPLEMENTATION ---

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
              const Text('Monitoring Active (Silent Mode)', style: TextStyle(fontStyle: FontStyle.italic)),
              const SizedBox(height: 40),
              ElevatedButton(
                onPressed: () {
                  Provider.of<StructureProvider>(context, listen: false).requestActivitySnapshot(
                    screenName: 'WELCOME_SCREEN',
                    reason: 'navigate_form_pressed',
                  );
                  Navigator.pushNamed(context, FormScreen.routeName);
                },
                child: const Text('Go to Registration Form'),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: () {
                  Provider.of<StructureProvider>(context, listen: false).requestActivitySnapshot(
                    screenName: 'WELCOME_SCREEN',
                    reason: 'navigate_banner_pressed',
                  );
                  Navigator.pushNamed(context, BannerScreen.routeName);
                },
                child: const Text('View Content Banner'),
              ),
              const SizedBox(height: 10),
              FilledButton.tonal(
                onPressed: () {
                  Provider.of<StructureProvider>(context, listen: false).requestActivitySnapshot(
                    screenName: 'WELCOME_SCREEN',
                    reason: 'navigate_checkout_pressed',
                  );
                  Navigator.pushNamed(context, PaymentCheckoutScreen.routeName);
                },
                child: const Text('💳 Checkout & Payment'),
              ),
              const SizedBox(height: 20),
              const DebugScreenshotStatus(),
            ],
          ),
        ),
      ),
    );
  }
}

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
  StructureProvider? _structureProvider;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _structureProvider = Provider.of<StructureProvider>(context, listen: false);
  }

  @override
  void initState() {
    super.initState();
    _usernameController.addListener(_logFormState);
    _emailController.addListener(_logFormState);
    _passwordController.addListener(_logFormState);

    if (_demoAutoFill) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _usernameController.text = 'demo_user';
        _emailController.text = 'demo@example.com';
        _passwordController.text = 'demo-password';
        setState(() {
          _trackingEnabled = false;
        });
        _logDemo('FORM_SCREEN autofill complete');
      });
    }
  }

  void _logFormState() {
    _logDemo(
      'FORM_SCREEN values username="${_usernameController.text}" email="${_emailController.text}" password_length=${_passwordController.text.length}',
    );
    _structureProvider?.requestActivitySnapshot(
      screenName: 'FORM_SCREEN',
      reason: 'text_input_change',
    );
  }

  void _captureFormInteraction(String reason) {
    _structureProvider?.requestActivitySnapshot(
      screenName: 'FORM_SCREEN',
      reason: reason,
    );
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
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
                decoration: const InputDecoration(labelText: 'Username', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _emailController,
                decoration: const InputDecoration(labelText: 'Email Address', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _passwordController,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder())
              ),
              const SizedBox(height: 20),
              CheckboxListTile(
                value: _trackingEnabled,
                onChanged: (value) {
                  setState(() {
                    _trackingEnabled = value ?? false;
                  });
                  _logDemo('FORM_SCREEN tracking_enabled=$_trackingEnabled');
                  _captureFormInteraction('checkbox_toggle');
                },
                title: const Text('Demo tracking toggle'),
                subtitle: const Text('Use this screen to verify checkbox logging'),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    _logDemo('FORM_SCREEN submit pressed');
                    _captureFormInteraction('submit_pressed');
                  },
                  child: const Text('SUBMIT DATA'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
                borderRadius: BorderRadius.circular(15)
              ),
              child: const Center(child: Text('PROMOTION BANNER #1', style: TextStyle(fontWeight: FontWeight.bold))),
            ),
            const SizedBox(height: 30),
            const Text(
              'Application Monitoring Overview',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 15),
            const Text(
              'This screen contains multiple paragraphs to test the tree walking depth. Every paragraph widget is tracked and logged in the console structure upon landing. Additionally, a silent snapshot of this scrolling content is being taken and saved to your local storage without interruption.',
              style: TextStyle(height: 1.5),
            ),
            const SizedBox(height: 15),
            const Text(
              'Silent screen capture is similar to Hubstaff behavior where the user experience is not impacted while data is captured for auditing and support purposes.',
              style: TextStyle(height: 1.5, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }
}

// --- NEW: PAYMENT & CHECKOUT SCREEN ---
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
  StructureProvider? _structureProvider;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _structureProvider = Provider.of<StructureProvider>(context, listen: false);
  }

  @override
  void initState() {
    super.initState();
    _cardholderController.addListener(_logCheckoutState);
    _cardNumberController.addListener(_logCheckoutState);
    _expiryController.addListener(_logCheckoutState);
    _cvvController.addListener(_logCheckoutState);
    _couponController.addListener(_logCheckoutState);

    if (_demoAutoFill) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _cardholderController.text = 'Demo User';
        _cardNumberController.text = '4242424242424242';
        _expiryController.text = '12/29';
        _cvvController.text = '123';
        _couponController.text = 'REVRAG50';
        _logDemo('PAYMENT_SCREEN autofill complete');
      });
    }
  }

  void _logCheckoutState() {
    _logDemo(
      'PAYMENT_SCREEN values cardholder="${_cardholderController.text}" card=${_cardNumberController.text} expiry="${_expiryController.text}" cvv_length=${_cvvController.text.length} coupon="${_couponController.text}"',
    );
    _structureProvider?.requestActivitySnapshot(
      screenName: 'PAYMENT_SCREEN',
      reason: 'text_input_change',
    );
  }

  void _captureCheckoutInteraction(String reason) {
    _structureProvider?.requestActivitySnapshot(
      screenName: 'PAYMENT_SCREEN',
      reason: reason,
    );
  }

  @override
  void dispose() {
    _cardholderController.dispose();
    _cardNumberController.dispose();
    _expiryController.dispose();
    _cvvController.dispose();
    _couponController.dispose();
    super.dispose();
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
              const Text('Order Items (2)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              const ListTile(leading: Icon(Icons.shopping_bag), title: Text('RevRag Pro License'), subtitle: Text('\$99.00')),
              const ListTile(leading: Icon(Icons.cloud_done), title: Text('AI Storage Addon'), subtitle: Text('\$15.00')),
              const Divider(),
              const SizedBox(height: 10),
              
              const Text('Payment Details', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              TextFormField(
                controller: _cardholderController,
                decoration: const InputDecoration(labelText: 'Cardholder Name', prefixIcon: Icon(Icons.person)),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _cardNumberController,
                decoration: const InputDecoration(labelText: 'Card Number', prefixIcon: Icon(Icons.credit_card)),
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
              const Text('Apply Coupon', style: TextStyle(fontWeight: FontWeight.bold)),
              Row(
                children: [
                   Expanded(
                    child: TextFormField(
                      controller: _couponController,
                      decoration: const InputDecoration(hintText: 'Enter code (e.g. REVRAG50)'),
                    ),
                   ),
                   const SizedBox(width: 10),
                   OutlinedButton(
                  onPressed: () {
                    _logDemo('PAYMENT_SCREEN coupon apply pressed: ${_couponController.text}');
                    _captureCheckoutInteraction('coupon_apply_pressed');
                  },
                  child: const Text('APPLY'),
                   ),
                ],
              ),
              
              const SizedBox(height: 30),
              Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(10)),
                child: Column(
                  children: const [
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Subtotal'), Text('\$114.00')]),
                    SizedBox(height: 5),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Tax'), Text('\$4.50')]),
                    Divider(),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Text('Total Amount', style: TextStyle(fontWeight: FontWeight.bold)),
                      Text('\$118.50', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
                    ]),
                  ],
                ),
              ),
              
              const SizedBox(height: 30),
              SizedBox(
                width: double.infinity, 
                height: 50, 
                child: FilledButton(
                  onPressed: () {
                    _logDemo('PAYMENT_SCREEN pay pressed');
                    _captureCheckoutInteraction('pay_pressed');
                  },
                  child: const Text('PAY SECURELY NOW'),
                )
              ),
            ],
          ),
        ),
      ),
    );
  }
}
