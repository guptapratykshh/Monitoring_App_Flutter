import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:screenshot/screenshot.dart';

/// Captures the widget tree as a JSON file and takes a PNG screenshot,
/// both saved to the device's external app storage:
///   <external>/ss/<SCREEN>.png
///   <external>/screenstructure/<SCREEN>.json
/// Triggered exactly once per screen landing.
class ScreenCaptureService extends ChangeNotifier {
  final ScreenshotController screenshotController = ScreenshotController();

  // Last capture metadata (shown in the debug overlay)
  String? lastScreen;
  String? lastJsonPath;
  String? lastPngPath;
  DateTime? lastCapturedAt;
  int captureCount = 0;

  /// Called from ScreenMonitor.initState — runs once per screen landing.
  Future<void> captureOnLanding(String screenName) async {
    try {
      final root = WidgetsBinding.instance.rootElement;
      if (root == null) return;

      final now = DateTime.now();
      final treeMap = _buildTree(root);

      final jsonPath = await _saveJson(screenName, treeMap, now);
      final pngPath  = await _saveScreenshot(screenName);

      lastScreen     = screenName;
      lastJsonPath   = jsonPath;
      lastPngPath    = pngPath;
      lastCapturedAt = now;
      captureCount  += 1;
      notifyListeners();

      debugPrint('[CAPTURE] $screenName → json: $jsonPath  png: $pngPath');
    } catch (e) {
      debugPrint('[CAPTURE] error for $screenName: $e');
    }
  }

  // ── Tree builder ────────────────────────────────────────────────────────────

  /// Flutter framework widgets that add no semantic value to the app tree.
  /// Internal widgets are flattened — their children are hoisted to the parent.
  static bool _isFrameworkInternal(String type) {
    // All private Flutter widgets (start with _)
    if (type.startsWith('_')) return true;
    // Generic type wrappers
    if (type.startsWith('NotificationListener<')) return true;
    if (type.startsWith('ValueListenableBuilder<')) return true;
    if (type.startsWith('ChangeNotifierProvider<')) return true;
    if (type.startsWith('Consumer<')) return true;
    if (type.startsWith('StreamBuilder<')) return true;
    if (type.startsWith('AnnotatedRegion<')) return true;

    const skip = {
      // Animation wrappers
      'AnimatedBuilder', 'AnimatedDefaultTextStyle', 'AnimatedPhysicalModel',
      'AnimatedTheme', 'AnimatedOpacity', 'AnimatedScale', 'AnimatedSize',
      'AnimatedSwitcher', 'AnimatedCrossFade',
      // Page transitions
      'FadeTransition', 'SlideTransition', 'ScaleTransition', 'RotationTransition',
      'FractionalTranslation', 'DualTransitionBuilder',
      // Focus management
      'Focus', 'FocusScope', 'FocusTraversalGroup',
      // Semantics
      'Semantics', 'ExcludeSemantics', 'BlockSemantics', 'MergeSemantics',
      'IndexedSemantics',
      // Gestures (framework level)
      'RawGestureDetector', 'GestureDetector', 'Listener',
      // Restoration
      'RestorationScope', 'UnmanagedRestorationScope', 'RootRestorationScope',
      // Media / theme
      'MediaQuery', 'Theme', 'CupertinoTheme',
      'InheritedCupertinoTheme', 'IconTheme', 'DefaultTextStyle',
      'DefaultSelectionStyle',
      // Scroll internals
      'ScrollConfiguration', 'PrimaryScrollController', 'Scrollable',
      'StretchingOverscrollIndicator', 'StretchEffect', 'ImageFiltered',
      // Overlay / theater
      'Overlay', 'TickerMode', 'OverlayPortal',
      // Layout internals
      'RepaintBoundary', 'KeyedSubtree', 'IgnorePointer', 'AbsorbPointer',
      'AnnotatedRegion', 'ColoredBox', 'ClipRect', 'ConstrainedBox',
      // Actions / shortcuts
      'Actions', 'Shortcuts', 'DefaultTextEditingShortcuts', 'ShortcutRegistrar',
      'TapRegionSurface',
      // App scaffolding
      'WidgetsApp', 'MaterialApp', 'MonitoringDemoApp', 'HeroControllerScope', 'Title',
      'Directionality', 'Localizations', 'SharedAppData',
      'ScrollNotificationObserver', 'ScaffoldMessenger', 'Offstage',
      // Route/navigator wrappers
      'Navigator', 'ModalBarrier',
      'AutomaticKeepAlive', 'KeepAlive', 'PageStorage',
      // View / rendering roots
      'View', 'RawView',
      // Internal monitoring wrapper (transparent pass-through)
      'ScreenMonitor',
      // Material internals
      'Material', 'PhysicalModel', 'PhysicalShape', 'InkWell',
      'CustomPaint', 'CustomMultiChildLayout', 'CustomSingleChildLayout',
      'FlexibleSpaceBarSettings', 'NavigationToolbar', 'LayoutId',
      // Text rendering internals (Text widget already captures the value)
      'RichText',
      // Provider
      'EmbedWidget', 'Screenshot',
      // Viewport internals
      'SliverPadding', 'SliverList',
      // Misc
      'Builder', 'ListenableBuilder', 'MouseRegion',
      'SafeArea', 'Tooltip', 'RawTooltip',
    };

    return skip.contains(type);
  }

  /// Recursively collect meaningful nodes.
  /// Internal widgets are transparent — their children are returned in-place.
  List<Map<String, dynamic>> _collectMeaningful(Element element) {
    final type = element.widget.runtimeType.toString();

    if (_isFrameworkInternal(type)) {
      // Pass through: gather meaningful nodes from children directly
      final results = <Map<String, dynamic>>[];
      element.visitChildren((child) => results.addAll(_collectMeaningful(child)));
      return results;
    }

    // Build the node for this meaningful widget
    final node = <String, dynamic>{'widget': type};

    if (element.widget is Text) {
      final v = (element.widget as Text).data;
      if (v != null && v.isNotEmpty) node['value'] = v;
    } else if (element.widget is EditableText) {
      node['value'] = (element.widget as EditableText).controller.text;
    }

    final children = <Map<String, dynamic>>[];
    element.visitChildren((child) => children.addAll(_collectMeaningful(child)));
    if (children.isNotEmpty) node['children'] = children;

    return [node];
  }

  Map<String, dynamic> _buildTree(Element root) {
    final nodes = _collectMeaningful(root);
    if (nodes.length == 1) return nodes.first;
    // Rare: multiple top-level meaningful nodes → wrap in a root
    return {'widget': 'Root', 'children': nodes};
  }

  // ── Persistence ─────────────────────────────────────────────────────────────

  /// Returns the external app-specific root, falling back to internal Documents.
  Future<Directory> _baseDir() async {
    if (!kIsWeb) {
      final ext = await getExternalStorageDirectory();
      if (ext != null) return ext;
    }
    return getApplicationDocumentsDirectory();
  }

  Future<String> _saveJson(
    String screenName,
    Map<String, dynamic> tree,
    DateTime capturedAt,
  ) async {
    final base    = await _baseDir();
    final dir     = Directory(p.join(base.path, 'screenstructure'));
    await dir.create(recursive: true);
    final filePath = p.join(dir.path, '$screenName.json');

    final payload = {
      'screen':      screenName,
      'captured_at': capturedAt.toIso8601String(),
      'tree':        tree,
    };

    await File(filePath).writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
    return filePath;
  }

  Future<String?> _saveScreenshot(String screenName) async {
    if (kIsWeb) return null;

    try {
      final base    = await _baseDir();
      final dir     = Directory(p.join(base.path, 'ss'));
      await dir.create(recursive: true);
      final fileName = '$screenName.png';
      await screenshotController.captureAndSave(dir.path, fileName: fileName);
      return p.join(dir.path, fileName);
    } catch (e) {
      debugPrint('[CAPTURE] screenshot error: $e');
      return null;
    }
  }
}
