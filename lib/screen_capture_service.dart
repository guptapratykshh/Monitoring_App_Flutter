import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:embed_flutter/embed_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:screenshot/screenshot.dart';

/// Captures the widget tree as a JSON file and takes a PNG screenshot,
/// both saved to the device's external app storage, then emits a debounced
/// widget-tree snapshot event for backend upload:
///   `<external>/ss/<SCREEN>.png`
///   `<external>/screenstructure/<SCREEN>.json`
/// The backend event is grouped by screen so rapid updates do not upload
/// every intermediate screenshot.
class ScreenCaptureService extends ChangeNotifier {
  final ScreenshotController screenshotController = ScreenshotController();
  final Map<String, Timer> _screenshotDebounceTimers = {};
  final Map<String, int> _captureGenerations = {};
  static const int _maxScreenshotUploadBytes = 1024 * 1024;

  // Last capture metadata (shown in the debug overlay)
  String? lastScreen;
  String? lastJsonPath;
  String? lastPngPath;
  DateTime? lastCapturedAt;
  int captureCount = 0;

  @override
  void dispose() {
    for (final timer in _screenshotDebounceTimers.values) {
      timer.cancel();
    }
    _screenshotDebounceTimers.clear();
    super.dispose();
  }

  /// Called from ScreenMonitor after the first frame of the active screen.
  /// The [screenRoot] must be the active route subtree, not the app root.
  Future<void> captureOnLanding(
    BuildContext context,
    String screenName,
  ) async {
    try {
      final screenRoot = _findActiveScreenRoot(context);
      if (screenRoot == null) return;

      final now = DateTime.now();
      final flowName = EmbedRouteManager().currentFlow;
      final snapshotsEnabled = EmbedWidget.isWidgetTreeSnapshotEnabled;
      final snapshot = buildSemanticScreenSnapshot(
        screenRoot,
        screenName: screenName,
      );
      debugPrint(
        '[CAPTURE] root=${screenRoot.widget.runtimeType} '
        'title=${snapshot['semantic']?['title']} '
        'buttons=${(snapshot['semantic']?['buttons'] as List?)?.length ?? 0} '
        'checkboxes=${(snapshot['semantic']?['checkboxes'] as List?)?.length ?? 0} '
        'fields=${(snapshot['semantic']?['fields'] as List?)?.length ?? 0}',
      );

      if (snapshotsEnabled) {
        final jsonPath = await _saveJson(screenName, snapshot, now);

        lastScreen = screenName;
        lastJsonPath = jsonPath;
        lastCapturedAt = now;
        captureCount += 1;
        notifyListeners();

        _scheduleScreenshot(screenName, snapshot, now, flowName);
      }

      embedEvent(
        EventKeys.ANALYTICS_DATA,
        AnalyticsDataEventPayload(
          event_name: 'screen_open',
          data: {
            'screen': screenName,
            'screen_name': screenName,
            'route': EmbedRouteManager().currentRoute,
          },
        ),
        flowName: flowName,
      );

      if (snapshotsEnabled) {
        debugPrint('[CAPTURE] $screenName → json: $lastJsonPath');
      } else {
        debugPrint('[CAPTURE] $screenName → snapshots disabled');
      }
    } catch (e) {
      debugPrint('[CAPTURE] error for $screenName: $e');
    }
  }

  /// Builds a route widget offstage and captures semantic JSON without visible
  /// navigation. This is used to prefetch route component structure from the
  /// first screen itself.
  Future<void> captureOffstageRoute(
    BuildContext hostContext, {
    required String screenName,
    required WidgetBuilder routeBuilder,
    String? flowName,
    OverlayState? overlayState,
  }) async {
    final snapshotsEnabled = EmbedWidget.isWidgetTreeSnapshotEnabled;
    if (!snapshotsEnabled) {
      debugPrint('[CAPTURE] offstage $screenName skipped → snapshots disabled');
      return;
    }

    final overlay =
        overlayState ?? Overlay.maybeOf(hostContext, rootOverlay: true);
    if (overlay == null) {
      debugPrint('[CAPTURE] offstage $screenName skipped → no overlay');
      return;
    }

    final key = GlobalKey();
    final entry = OverlayEntry(
      builder: (context) => Offstage(
        offstage: true,
        child: IgnorePointer(
          child: KeyedSubtree(
            key: key,
            child: Builder(builder: routeBuilder),
          ),
        ),
      ),
    );

    try {
      overlay.insert(entry);
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      final builtContext = key.currentContext;
      final root = builtContext is Element ? _descendToSemanticRoot(builtContext) : null;
      if (root == null) {
        debugPrint('[CAPTURE] offstage $screenName skipped → no semantic root');
        return;
      }

      final now = DateTime.now();
      final snapshot = buildSemanticScreenSnapshot(
        root,
        screenName: screenName,
      );
      final jsonPath = await _saveJson(screenName, snapshot, now);
      lastScreen = screenName;
      lastJsonPath = jsonPath;
      lastCapturedAt = now;
      captureCount += 1;
      notifyListeners();

      embedEvent(
        EventKeys.WIDGET_TREE_SNAPSHOT,
        WidgetTreeSnapshotEventPayload(
          screen_name: screenName,
          widget_tree: jsonEncode(snapshot),
        ),
        flowName: flowName ?? EmbedRouteManager().currentFlow,
      );
      debugPrint('[CAPTURE] offstage $screenName → json: $jsonPath');
    } catch (e) {
      debugPrint('[CAPTURE] offstage error for $screenName: $e');
    } finally {
      entry.remove();
    }
  }

  /// Find the active screen subtree beneath the `ScreenMonitor` element.
  /// This avoids capturing the whole navigator stack and stale overlay routes.
  Element? _findActiveScreenRoot(BuildContext context) {
    Element? root;
    context.visitChildElements((child) {
      root ??= _descendToSemanticRoot(child);
    });
    return root;
  }

  Element? _descendToSemanticRoot(Element element) {
    final type = element.widget.runtimeType.toString();
    if (_kTransparentWidgetTypes.contains(type) ||
        _kExcludeSubtrees.contains(type) ||
        _isWrapperType(type) ||
        type == 'ScreenMonitor') {
      Element? found;
      element.visitChildElements((child) {
        found ??= _descendToSemanticRoot(child);
      });
      return found;
    }
    return element;
  }

  // ── Persistence ─────────────────────────────────────────────────────────────

  /// Returns the external app-specific root, falling back to internal Documents.
  Future<Directory> _baseDir() async {
    if (!kIsWeb && Platform.isAndroid) {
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
    final base = await _baseDir();
    final dir = Directory(p.join(base.path, 'screenstructure'));
    await dir.create(recursive: true);
    final filePath = p.join(dir.path, '$screenName.json');

    await File(filePath).writeAsString(
      const JsonEncoder.withIndent('  ').convert(tree),
    );
    return filePath;
  }

  Future<String?> _saveScreenshot(String screenName) async {
    if (kIsWeb) return null;

    try {
      final base = await _baseDir();
      final dir = Directory(p.join(base.path, 'ss'));
      await dir.create(recursive: true);
      final fileName = '$screenName.png';
      await screenshotController.captureAndSave(dir.path, fileName: fileName);
      return p.join(dir.path, fileName);
    } catch (e) {
      debugPrint('[CAPTURE] screenshot error: $e');
      return null;
    }
  }

  Future<String?> _readScreenshotBase64(String? pngPath) async {
    if (pngPath == null || pngPath.isEmpty) return null;
    try {
      final file = File(pngPath);
      if (!await file.exists()) return null;

      final length = await file.length();
      if (length > _maxScreenshotUploadBytes) {
        debugPrint(
          '[CAPTURE] screenshot base64 skipped: file too large ($length bytes)',
        );
        return null;
      }

      final bytes = await file.readAsBytes();
      return base64Encode(bytes);
    } catch (e) {
      debugPrint('[CAPTURE] screenshot base64 error: $e');
      return null;
    }
  }

  void _scheduleScreenshot(
    String screenName,
    Map<String, dynamic> snapshot,
    DateTime captureTime,
    String? flowName,
  ) {
    final generation = (_captureGenerations[screenName] ?? 0) + 1;
    _captureGenerations[screenName] = generation;

    _screenshotDebounceTimers[screenName]?.cancel();
    _screenshotDebounceTimers[screenName] =
        Timer(EventHelper.widgetTreeSnapshotDebounceDuration, () async {
      if (_captureGenerations[screenName] != generation) {
        return;
      }

      final pngPath = await _saveScreenshot(screenName);
      if (_captureGenerations[screenName] != generation) {
        return;
      }
      final screenshotBase64 = await _readScreenshotBase64(pngPath);
      if (_captureGenerations[screenName] != generation) {
        return;
      }

      lastPngPath = pngPath;
      lastCapturedAt = captureTime;
      notifyListeners();
      debugPrint('[CAPTURE] $screenName → png: $pngPath');

      embedEvent(
        EventKeys.WIDGET_TREE_SNAPSHOT,
        WidgetTreeSnapshotEventPayload(
          screen_name: screenName,
          widget_tree: jsonEncode(snapshot),
          screenshot_path: pngPath,
          data: screenshotBase64 == null
              ? null
              : <String, dynamic>{
                  'screenshot_base64': screenshotBase64,
                  'screenshot_encoding': 'base64',
                },
        ),
        flowName: flowName,
      );

      _screenshotDebounceTimers.remove(screenName);
    });
  }
}

const Set<String> _kTransparentWidgetTypes = {
  'Align',
  'AnimatedPadding',
  'AspectRatio',
  'Builder',
  'Center',
  'ClipRect',
  'ColoredBox',
  'ConstrainedBox',
  'Container',
  'CupertinoPageTransition',
  'DecoratedBox',
  'DecoratedBoxTransition',
  'DefaultTextStyle',
  'Directionality',
  'Expanded',
  'ExcludeFocus',
  'Flexible',
  'Focus',
  'FocusScope',
  'FocusTraversalGroup',
  'FractionallySizedBox',
  'GestureDetector',
  'IconTheme',
  'Ink',
  'InputDecorator',
  'IntrinsicHeight',
  'LimitedBox',
  'ListBody',
  'ListenableBuilder',
  'MediaQuery',
  'MatrixTransition',
  'MetaData',
  'MouseRegion',
  'Offstage',
  'Opacity',
  'Overlay',
  'OverlayPortal',
  'Padding',
  'PageStorage',
  'PhysicalModel',
  'PhysicalShape',
  'Positioned',
  'PositionedDirectional',
  'PrimaryScrollController',
  'RepaintBoundary',
  'RestorationScope',
  'SafeArea',
  'Scaffold',
  'ScaffoldMessenger',
  'ScrollConfiguration',
  'Scrollable',
  'ScrollNotificationObserver',
  'Scrollbar',
  'SizedBox',
  'SingleChildScrollView',
  'SliverPadding',
  'SliverList',
  'Stack',
  'StretchEffect',
  'StretchingOverscrollIndicator',
  'TabBarView',
  'TextFieldTapRegion',
  'TextSelectionGestureDetector',
  'Theme',
  'TickerMode',
  'Transform',
  'ValueListenableBuilder',
  'Viewport',
  'WidgetsApp',
};

const Set<String> _kExcludeSubtrees = {
  '_DebugCaptureStatus',
};

const Set<String> _kButtonWidgetTypes = {
  'BackButton',
  'ElevatedButton',
  'FilledButton',
  'FilledButton.tonal',
  'IconButton',
  'OutlinedButton',
  'PopupMenuButton',
  'TextButton',
};

const Set<String> _kFieldWidgetTypes = {
  'TextFormField',
};

const Set<String> _kListWidgetTypes = {
  'ListTile',
};

@visibleForTesting
Map<String, dynamic> buildSemanticScreenSnapshot(
  Element root, {
  required String screenName,
}) {
  final semanticTree = _semanticNodeForElement(root);
  final flattened = _collectSemanticFacts(semanticTree);

  return {
    'screen': screenName,
    'captured_at': DateTime.now().toIso8601String(),
    'semantic': {
      'title': flattened.primaryTitle,
      'buttons': flattened.buttons,
      'checkboxes': flattened.checkboxes,
      'fields': flattened.fields,
      'lists': flattened.lists,
      'texts': flattened.texts,
    },
  };
}

_SemanticNode? _semanticNodeForElement(Element element) {
  final type = element.widget.runtimeType.toString();

  if (_kExcludeSubtrees.contains(type)) {
    return null;
  }

  if (type == 'Text') {
    final text = (element.widget as Text).data?.trim();
    if (text == null || text.isEmpty) return null;
    return _SemanticNode(role: 'text', text: text);
  }

  if (type == 'AppBar') {
    final title = _extractAppBarTitle(element.widget);
    return _SemanticNode(
      role: 'header',
      text: title,
    );
  }

  if (_kButtonWidgetTypes.contains(type)) {
    final label = _extractButtonLabel(element);
    final metadata = <String, dynamic>{
      'kind': _buttonKind(type),
      'enabled': _isButtonEnabled(element.widget),
    };
    return _SemanticNode(
      role: 'button',
      text: label,
      metadata: metadata,
    );
  }

  if (_kFieldWidgetTypes.contains(type)) {
    final labels = _extractFieldLabels(element);
    final value = _extractEditableValue(element);
    final secure = _isSensitiveField(labels, value, element.widget);
    return _SemanticNode(
      role: 'field',
      text: labels.isEmpty ? null : labels.first,
      value: secure ? _redactValue(value) : value,
      metadata: {
        'labels': labels,
        'secure': secure,
        'kind': 'text_field',
      },
    );
  }

  if (type == 'CheckboxListTile') {
    final widget = element.widget as CheckboxListTile;
    final labels = _extractCheckboxLabels(widget, element);
    return _SemanticNode(
      role: 'checkbox',
      text: labels.isEmpty ? null : labels.first,
      value: widget.value == true ? 'checked' : 'unchecked',
      metadata: {
        'checked': widget.value == true,
        'labels': labels,
        'enabled': widget.onChanged != null,
        'kind': 'checkbox_list_tile',
      },
    );
  }

  if (type == 'Checkbox') {
    return null;
  }

  if (_kListWidgetTypes.contains(type)) {
    final item = element.widget as ListTile;
    final labels = _extractListTileLabels(item, element);
    return _SemanticNode(
      role: 'list_item',
      text: labels.isEmpty ? null : labels.first,
      metadata: {
        if (labels.isNotEmpty) 'labels': labels,
        'kind': 'list_item',
      },
    );
  }

  if (type == 'TextField' || type == 'EditableText') {
    return null;
  }

  if (type.startsWith('_')) {
    final children = _semanticChildrenOf(element);
    if (children.isEmpty) return null;
    return _SemanticNode(role: 'group', children: children);
  }

  if (_kTransparentWidgetTypes.contains(type) || _isWrapperType(type)) {
    final children = _semanticChildrenOf(element);
    if (children.isEmpty) return null;
    if (children.length == 1) return children.first;
    return _SemanticNode(role: 'group', children: children);
  }

  final children = _semanticChildrenOf(element);
  if (children.isEmpty) {
    return null;
  }

  return _SemanticNode(
    role: _isProbablyScreen(type) ? 'screen' : 'group',
    text: _isProbablyScreen(type) ? type : null,
    children: children,
  );
}

List<_SemanticNode> _semanticChildrenOf(Element element) {
  final children = <_SemanticNode>[];
  element.visitChildren((child) {
    final childNode = _semanticNodeForElement(child);
    if (childNode != null) {
      children.add(childNode);
    }
  });
  return children;
}

bool _isWrapperType(String type) {
  return type.startsWith('NotificationListener<') ||
      type.startsWith('ValueListenableBuilder<') ||
      type.startsWith('ChangeNotifierProvider<') ||
      type.startsWith('Consumer<') ||
      type.startsWith('StreamBuilder<') ||
      type.startsWith('AnnotatedRegion<') ||
      type.startsWith('InheritedTheme') ||
      type.startsWith('HeroControllerScope') ||
      type.startsWith('RouteAware');
}

bool _isProbablyScreen(String type) {
  return type.endsWith('Screen') || type.endsWith('Page');
}

String? _extractAppBarTitle(Widget widget) {
  if (widget is AppBar) {
    return _firstTextFromWidget(widget.title);
  }
  return null;
}

String? _extractButtonLabel(Element element) {
  final widget = element.widget;

  if (widget is BackButton) {
    return 'Back';
  }

  if (widget is IconButton) {
    final tooltip = widget.tooltip?.trim();
    if (tooltip != null && tooltip.isNotEmpty) {
      return tooltip;
    }
  }

  final label = _firstTextInSubtree(element);
  if (label != null && label.isNotEmpty) {
    return label;
  }

  return widget.runtimeType.toString();
}

String _buttonKind(String type) {
  switch (type) {
    case 'BackButton':
      return 'back';
    case 'ElevatedButton':
    case 'FilledButton':
    case 'FilledButton.tonal':
      return 'primary';
    case 'OutlinedButton':
      return 'secondary';
    case 'TextButton':
      return 'text';
    case 'IconButton':
      return 'icon';
    case 'PopupMenuButton':
      return 'menu';
    default:
      return 'button';
  }
}

bool _isButtonEnabled(Object widget) {
  if (widget is BackButton) return true;
  if (widget is ElevatedButton) return widget.onPressed != null;
  if (widget is FilledButton) return widget.onPressed != null;
  if (widget is OutlinedButton) return widget.onPressed != null;
  if (widget is TextButton) return widget.onPressed != null;
  if (widget is IconButton) return widget.onPressed != null;
  if (widget is PopupMenuButton) return true;
  return true;
}

List<String> _extractFieldLabels(Element element) {
  final labels = <String>[];

  if (labels.isEmpty) {
    _addTextIfPresent(labels, _firstTextInSubtree(element));
  }

  return labels;
}

List<String> _extractCheckboxLabels(CheckboxListTile widget, Element element) {
  final labels = <String>[];

  _addTextIfPresent(labels, _firstTextFromWidget(widget.title));
  _addTextIfPresent(labels, _firstTextFromWidget(widget.subtitle));

  if (labels.isEmpty) {
    _addTextIfPresent(labels, _firstTextInSubtree(element));
  }

  return labels;
}

List<String> _extractListTileLabels(ListTile widget, Element element) {
  final labels = <String>[];

  _addTextIfPresent(labels, _firstTextFromWidget(widget.title));
  _addTextIfPresent(labels, _firstTextFromWidget(widget.subtitle));

  if (labels.isEmpty) {
    _addTextIfPresent(labels, _firstTextInSubtree(element));
  }

  return labels;
}

void _addTextIfPresent(List<String> values, String? text) {
  final trimmed = text?.trim();
  if (trimmed != null && trimmed.isNotEmpty) {
    values.add(trimmed);
  }
}

String? _firstTextFromWidget(Widget? widget) {
  if (widget is Text) {
    final text = widget.data?.trim();
    if (text != null && text.isNotEmpty) {
      return text;
    }
  }
  return null;
}

String? _firstTextInSubtree(Element element) {
  String? found;

  void visit(Element current) {
    if (found != null) return;

    final widget = current.widget;
    if (widget is Text) {
      final text = widget.data?.trim();
      if (text != null && text.isNotEmpty) {
        found = text;
        return;
      }
    }

    current.visitChildren(visit);
  }

  element.visitChildren(visit);
  return found;
}

String _extractEditableValue(Element element,
    [List<_SemanticNode> children = const []]) {
  final widget = element.widget;
  if (widget is TextFormField) {
    final controllerValue = widget.controller?.text;
    if (controllerValue != null && controllerValue.isNotEmpty) {
      return controllerValue;
    }
  }
  if (widget is TextField) {
    final controllerValue = widget.controller?.text;
    if (controllerValue != null && controllerValue.isNotEmpty) {
      return controllerValue;
    }
  }
  if (widget is EditableText) {
    return widget.controller.text;
  }
  for (final child in children) {
    final value = child.value;
    if (value != null && value.isNotEmpty) {
      return value;
    }
    final nested = _extractValueFromNode(child);
    if (nested != null && nested.isNotEmpty) {
      return nested;
    }
  }
  return '';
}

String? _extractValueFromNode(_SemanticNode node) {
  if (node.value != null && node.value!.isNotEmpty) {
    return node.value;
  }
  for (final child in node.children) {
    final nested = _extractValueFromNode(child);
    if (nested != null && nested.isNotEmpty) {
      return nested;
    }
  }
  return null;
}

bool _isSensitiveField(List<String> labels, String value, Object widget) {
  final joined =
      '${labels.join(' ')} $value ${widget.runtimeType}'.toLowerCase();
  const sensitiveTokens = [
    'password',
    'passcode',
    'pin',
    'cvv',
    'cvc',
    'card number',
    'credit card',
    'secret',
    'otp',
    'token',
  ];

  return sensitiveTokens.any(joined.contains);
}

String _redactValue(String value) {
  if (value.isEmpty) return value;
  if (value.length <= 4) return '••••';
  return '••••${value.substring(value.length - 4)}';
}

_SemanticFacts _collectSemanticFacts(_SemanticNode? node) {
  final facts = _SemanticFacts();
  if (node == null) return facts;

  void visit(_SemanticNode current) {
    final text = current.text?.trim();
    switch (current.role) {
      case 'header':
        if (facts.primaryTitle == null && text != null && text.isNotEmpty) {
          facts.primaryTitle = text;
          facts._capturedTexts.add(text);
        }
        break;
      case 'button':
        final buttonEntry = {
          if (text != null && text.isNotEmpty) 'label': text,
          if (current.metadata != null) ...current.metadata!,
        };
        facts.buttons.add(buttonEntry);
        if (text != null && text.isNotEmpty) {
          facts._capturedTexts.add(text);
        }
        break;
      case 'field':
        final fieldEntry = {
          if (text != null && text.isNotEmpty) 'label': text,
          if (current.value != null) 'value': current.value,
          if (current.metadata != null) ...current.metadata!,
        };
        facts.fields.add(fieldEntry);
        if (text != null && text.isNotEmpty) {
          facts._capturedTexts.add(text);
        }
        break;
      case 'toggle':
      case 'checkbox':
        final toggleEntry = {
          if (text != null && text.isNotEmpty) 'label': text,
          if (current.metadata != null) ...current.metadata!,
        };
        facts.checkboxes.add(toggleEntry);
        if (text != null && text.isNotEmpty) {
          facts._capturedTexts.add(text);
        }
        break;
      case 'list_item':
        final listEntry = {
          if (text != null && text.isNotEmpty) 'title': text,
          if (current.metadata != null) ...current.metadata!,
        };
        facts.lists.add(listEntry);
        if (text != null && text.isNotEmpty) {
          facts._capturedTexts.add(text);
        }
        break;
      case 'text':
        if (text != null &&
            text.isNotEmpty &&
            !facts._capturedTexts.contains(text)) {
          facts.texts.add(text);
        }
        break;
      case 'screen':
      case 'group':
        break;
    }

    for (final child in current.children) {
      visit(child);
    }
  }

  visit(node);
  facts.texts = facts.texts.toSet().toList();
  return facts;
}

class _SemanticNode {
  final String role;
  final String? text;
  final String? value;
  final Map<String, dynamic>? metadata;
  final List<_SemanticNode> children;

  _SemanticNode({
    required this.role,
    this.text,
    this.value,
    this.metadata,
    List<_SemanticNode>? children,
  }) : children = children ?? const [];

  Map<String, dynamic> toJson() => {
        'role': role,
        if (text != null && text!.isNotEmpty) 'text': text,
        if (value != null && value!.isNotEmpty) 'value': value,
        if (metadata != null && metadata!.isNotEmpty) 'metadata': metadata,
        if (children.isNotEmpty)
          'children': children.map((c) => c.toJson()).toList(),
      };
}

class _SemanticFacts {
  String? primaryTitle;
  List<Map<String, dynamic>> buttons = [];
  List<Map<String, dynamic>> checkboxes = [];
  List<Map<String, dynamic>> fields = [];
  List<Map<String, dynamic>> lists = [];
  List<String> texts = [];
  final Set<String> _capturedTexts = <String>{};
}
