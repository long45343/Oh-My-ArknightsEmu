import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/keymap_model.dart';
import '../theme/win11_theme.dart';
import 'win11_controls.dart';

/// Identifies which key slot is currently waiting for a keyboard press.
enum _CaptureKind { bindingKey, dpadUp, dpadDown, dpadLeft, dpadRight, toggleKey }

class _CaptureTarget {
  const _CaptureTarget(this.kind, {this.bindingId});

  final _CaptureKind kind;
  final String? bindingId;

  @override
  bool operator ==(Object other) =>
      other is _CaptureTarget &&
      other.kind == kind &&
      other.bindingId == bindingId;

  @override
  int get hashCode => Object.hash(kind, bindingId);
}

enum _DragHandle { body, swipeStart, swipeEnd, dpadRadius }

/// Visual, humane Win11 Fluent keymap editor rendered directly over the 16:9 viewport.
class KeymapEditorOverlay extends StatefulWidget {
  const KeymapEditorOverlay({
    super.key,
    required this.palette,
    required this.initialProfile,
    required this.profileFiles,
    required this.activeProfilePath,
    this.liveTextureId,
    this.fallbackImage,
    required this.hudVisible,
    required this.hudOpacity,
    required this.onHudConfigChanged,
    required this.onSelectProfileFile,
    required this.onSave,
    required this.onCancel,
  });

  final Win11Palette palette;
  final KeymapProfileModel initialProfile;
  final List<String> profileFiles;
  final String activeProfilePath;
  final int? liveTextureId;
  final ui.Image? fallbackImage;
  final bool hudVisible;
  final double hudOpacity;
  final void Function(bool visible, double opacity) onHudConfigChanged;
  final ValueChanged<String> onSelectProfileFile;
  final void Function(KeymapProfileModel profile, String? newFileName) onSave;
  final VoidCallback onCancel;

  @override
  State<KeymapEditorOverlay> createState() => _KeymapEditorOverlayState();
}

class _KeymapEditorOverlayState extends State<KeymapEditorOverlay> {
  static const int _maxUndoHistory = 50;
  static const double _coordMin = 0.02;
  static const double _coordMax = 0.98;
  static const double _snapThreshold = 0.004;
  static const double _guideThreshold = 0.007;

  late KeymapProfileModel _profile;
  late bool _hudVisible;
  late double _hudOpacity;

  final List<KeymapProfileModel> _undoStack = [];
  String? _selectedId;
  _CaptureTarget? _captureTarget;
  String? _newFileName;

  // Drag & alignment guide state (anchored to stationary _canvasKey)
  final GlobalKey _canvasKey = GlobalKey();
  String? _draggingId;
  _DragHandle? _dragHandle;
  Offset _dragGrabOffsetPx = Offset.zero;
  double _dragRadiusGrabOffset = 0.0;
  KeymapProfileModel? _preDragProfile;
  KeymapProfileModel? _preLabelEditProfile;
  double? _guideX;
  double? _guideY;
  Offset? _dragReadoutNorm;
  double? _dragReadoutRadius;

  // Inline "新建方案" modal state
  bool _showNewModal = false;
  int _newTemplateIndex = 0; // 0: 空白, 1: 基于明日方舟默认, 2: 复制当前
  final TextEditingController _newNameController = TextEditingController();
  final FocusNode _newNameFocusNode = FocusNode();

  // Inspector label editing state
  final TextEditingController _labelController = TextEditingController();
  final FocusNode _labelFocusNode = FocusNode();
  bool _syncingLabelText = false;

  // Root focus for keyboard capture / Ctrl+Z / Delete / arrow nudge
  final FocusNode _editorFocusNode = FocusNode(debugLabel: 'keymap_editor');

  // Subtle status banner inside canvas
  String? _hintBanner;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    _profile = widget.initialProfile.deepCopy();
    _hudVisible = widget.hudVisible;
    _hudOpacity = widget.hudOpacity.clamp(0.20, 0.90);
    _labelFocusNode.addListener(_onLabelFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editorFocusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant KeymapEditorOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeProfilePath != oldWidget.activeProfilePath ||
        widget.initialProfile != oldWidget.initialProfile) {
      _profile = widget.initialProfile.deepCopy();
      _undoStack.clear();
      _selectedId = null;
      _captureTarget = null;
      _newFileName = null;
      _syncInspectorLabel();
    }
    if (widget.hudVisible != oldWidget.hudVisible) {
      _hudVisible = widget.hudVisible;
    }
    if (widget.hudOpacity != oldWidget.hudOpacity) {
      _hudOpacity = widget.hudOpacity.clamp(0.20, 0.90);
    }
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _labelFocusNode.removeListener(_onLabelFocusChanged);
    _labelFocusNode.dispose();
    _labelController.dispose();
    _newNameFocusNode.dispose();
    _newNameController.dispose();
    _editorFocusNode.dispose();
    super.dispose();
  }

  void _onLabelFocusChanged() {
    if (_labelFocusNode.hasFocus) {
      _preLabelEditProfile = _profile.deepCopy();
    } else {
      if (_preLabelEditProfile != null && _preLabelEditProfile != _profile) {
        _pushUndo(_preLabelEditProfile);
      }
      _preLabelEditProfile = null;
      if (mounted) {
        _editorFocusNode.requestFocus();
      }
    }
  }

  KeymapBindingModel? get _selectedBinding {
    if (_selectedId == null) return null;
    for (final b in _profile.bindings) {
      if (b.id == _selectedId) return b;
    }
    return null;
  }

  void _showHint(String text, {int seconds = 3}) {
    _hintTimer?.cancel();
    setState(() => _hintBanner = text);
    _hintTimer = Timer(Duration(seconds: seconds), () {
      if (mounted) setState(() => _hintBanner = null);
    });
  }

  void _pushUndo([KeymapProfileModel? snapshot]) {
    _undoStack.add((snapshot ?? _profile).deepCopy());
    if (_undoStack.length > _maxUndoHistory) {
      _undoStack.removeAt(0);
    }
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    setState(() {
      _profile = _undoStack.removeLast();
      _captureTarget = null;
      if (_selectedId != null &&
          !_profile.bindings.any((b) => b.id == _selectedId)) {
        _selectedId = null;
      }
      _syncInspectorLabel();
    });
    _showHint('已撤销上一步操作', seconds: 2);
  }

  void _selectBinding(String? id, {bool startCapture = false}) {
    setState(() {
      _selectedId = id;
      _captureTarget = (startCapture && id != null)
          ? _CaptureTarget(_CaptureKind.bindingKey, bindingId: id)
          : null;
      _syncInspectorLabel();
    });
    if (!_labelFocusNode.hasFocus && !_newNameFocusNode.hasFocus) {
      _editorFocusNode.requestFocus();
    }
  }

  void _syncInspectorLabel() {
    final sel = _selectedBinding;
    final targetText = sel?.label ?? '';
    if (_labelController.text == targetText) return;
    _syncingLabelText = true;
    _labelController.value = TextEditingValue(
      text: targetText,
      selection: TextSelection.collapsed(offset: targetText.length),
    );
    _syncingLabelText = false;
  }

  void _updateBinding(
    String id,
    KeymapBindingModel Function(KeymapBindingModel current) updater, {
    bool recordUndo = true,
  }) {
    final idx = _profile.bindings.indexWhere((b) => b.id == id);
    if (idx < 0) return;
    final current = _profile.bindings[idx];
    final next = updater(current);
    if (next == current) return;
    if (recordUndo) _pushUndo();
    final updated = List<KeymapBindingModel>.from(_profile.bindings);
    updated[idx] = next;
    setState(() {
      _profile = _profile.copyWith(bindings: updated);
    });
  }

  void _deleteBinding(String id) {
    final idx = _profile.bindings.indexWhere((b) => b.id == id);
    if (idx < 0) return;
    final removed = _profile.bindings[idx];
    _pushUndo();
    final updated = List<KeymapBindingModel>.from(_profile.bindings)
      ..removeAt(idx);
    setState(() {
      _profile = _profile.copyWith(bindings: updated);
      if (_selectedId == id) {
        _selectedId = null;
        _syncInspectorLabel();
      }
      if (_captureTarget?.bindingId == id) {
        _captureTarget = null;
      }
    });
    _showHint('已删除「${removed.displayCaption}」，按 Ctrl+Z 可撤销', seconds: 2);
  }

  /// Picks a non-overlapping normalized position near the center for newly added nodes.
  Offset _findFreshPosition(Offset base) {
    double cx = base.dx;
    double cy = base.dy;
    for (int attempt = 0; attempt < 12; attempt++) {
      final overlaps = _profile.bindings.any((b) {
        if (b.kind == KeymapBindingKind.keyRemap) return false;
        final bx = b.kind == KeymapBindingKind.swipe ? b.x1 : b.x;
        final by = b.kind == KeymapBindingKind.swipe ? b.y1 : b.y;
        return (bx - cx).abs() < 0.045 && (by - cy).abs() < 0.06;
      });
      if (!overlaps) break;
      cx = (cx + 0.055).clamp(_coordMin + 0.06, _coordMax - 0.06);
      cy = (cy + 0.045).clamp(_coordMin + 0.08, _coordMax - 0.08);
    }
    return Offset(cx, cy);
  }

  void _addBinding(KeymapBindingKind kind) {
    _pushUndo();
    late final KeymapBindingModel created;
    bool autoCapture = true;

    switch (kind) {
      case KeymapBindingKind.tap:
        final pos = _findFreshPosition(const Offset(0.50, 0.50));
        created = KeymapBindingModel.tap(
          id: _profile.generateUniqueId('tap'),
          label: '点击',
          x: pos.dx,
          y: pos.dy,
        );
        break;
      case KeymapBindingKind.repeatTap:
        final pos = _findFreshPosition(const Offset(0.56, 0.50));
        created = KeymapBindingModel.repeatTap(
          id: _profile.generateUniqueId('repeat'),
          label: '连点',
          x: pos.dx,
          y: pos.dy,
          intervalMs: 100,
        );
        break;
      case KeymapBindingKind.swipe:
        final pos = _findFreshPosition(const Offset(0.42, 0.52));
        created = KeymapBindingModel.swipe(
          id: _profile.generateUniqueId('swipe'),
          label: '滑动',
          x1: pos.dx,
          y1: pos.dy,
          x2: (pos.dx + 0.16).clamp(_coordMin, _coordMax),
          y2: pos.dy,
          durationMs: 180,
          steps: 8,
        );
        break;
      case KeymapBindingKind.dpad:
        final pos = _findFreshPosition(const Offset(0.18, 0.72));
        created = KeymapBindingModel.dpad(
          id: _profile.generateUniqueId('dpad'),
          label: '方向摇杆',
          up: 'W',
          down: 'S',
          left: 'A',
          right: 'D',
          gamepadStick: GamepadStick.leftStick,
          x: pos.dx,
          y: pos.dy,
          radius: 0.11,
        );
        autoCapture = false;
        break;
      case KeymapBindingKind.keyRemap:
        final escUsed = _isKeyInUse('Esc');
        created = KeymapBindingModel.keyRemap(
          id: _profile.generateUniqueId('back'),
          label: '返回',
          key: escUsed ? null : 'Esc',
          gamepad: escUsed ? null : 'B',
          linuxCode: AndroidLinuxKeyCode.back,
        );
        autoCapture = escUsed;
        break;
    }

    final updated = List<KeymapBindingModel>.from(_profile.bindings)
      ..add(created);
    setState(() {
      _profile = _profile.copyWith(bindings: updated);
      _selectedId = created.id;
      _captureTarget = autoCapture
          ? _CaptureTarget(_CaptureKind.bindingKey, bindingId: created.id)
          : null;
      _syncInspectorLabel();
    });
    _editorFocusNode.requestFocus();

    if (autoCapture) {
      _showHint('已添加「${created.displayCaption}」，直接按下键盘按键完成绑定，或拖动到目标位置');
    } else if (kind == KeymapBindingKind.dpad) {
      _showHint('已添加 WASD 方向摇杆，拖动中心移动位置，拖动右下角手柄缩放半径');
    } else {
      _showHint('已添加安卓返回键（Esc），可在上方芯片或左下角面板调整');
    }
  }

  void _restoreArknightsDefault() {
    _pushUndo();
    setState(() {
      _profile = KeymapProfileModel.arknightsDefault().copyWith(
        name: _profile.name.isEmpty ? '明日方舟默认 (16:9)' : _profile.name,
      );
      _selectedId = null;
      _captureTarget = null;
      _syncInspectorLabel();
    });
    _showHint('已恢复明日方舟默认键位（暂停 / 2倍速 / 技能 / 撤退 / 返回）');
  }

  void _openNewProfileModal() {
    _newNameController.text = '';
    setState(() {
      _captureTarget = null;
      _newTemplateIndex = 1;
      _showNewModal = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _newNameFocusNode.requestFocus();
    });
  }

  void _confirmCreateNewProfile() {
    final rawName = _newNameController.text.trim();
    final name = rawName.isEmpty ? '我的方案' : rawName;
    final fileName = KeymapProfileModel.sanitizeFileName(name);

    KeymapProfileModel created;
    if (_newTemplateIndex == 0) {
      created = KeymapProfileModel.empty(name);
    } else if (_newTemplateIndex == 1) {
      created = KeymapProfileModel.arknightsDefault().copyWith(name: name);
    } else {
      created = _profile.deepCopy().copyWith(name: name);
    }

    _pushUndo();
    setState(() {
      _profile = created;
      _newFileName = fileName;
      _selectedId = null;
      _captureTarget = null;
      _showNewModal = false;
      _syncInspectorLabel();
    });
    _editorFocusNode.requestFocus();
    _showHint('已创建新方案「$name」，保存时将生成 profiles\\$fileName');
  }

  bool _isKeyInUse(String vkName, {String? excludeBindingId}) {
    final target = KeymapKeyHelper.canonicalKey(vkName);
    if (target == null) return false;
    for (final b in _profile.bindings) {
      if (b.id == excludeBindingId) continue;
      for (final k in b.assignedKeys) {
        if (KeymapKeyHelper.canonicalKey(k) == target) return true;
      }
    }
    return false;
  }

  String? _findDuplicateOwner(String vkName, {String? excludeBindingId}) {
    final target = KeymapKeyHelper.canonicalKey(vkName);
    if (target == null) return null;
    for (final b in _profile.bindings) {
      if (b.id == excludeBindingId) continue;
      for (final k in b.assignedKeys) {
        if (KeymapKeyHelper.canonicalKey(k) == target) {
          return b.displayCaption;
        }
      }
    }
    return null;
  }

  void _applyCapturedKey(String vkName) {
    final target = _captureTarget;
    if (target == null) return;

    final display = KeymapKeyHelper.displayLabel(vkName);

    if (target.kind == _CaptureKind.toggleKey) {
      _pushUndo();
      setState(() {
        _profile = _profile.copyWith(toggleKey: vkName);
        _captureTarget = null;
      });
      _showHint('映射总开关已设为「$display」', seconds: 2);
      return;
    }

    final id = target.bindingId;
    if (id == null) {
      setState(() => _captureTarget = null);
      return;
    }

    final duplicateOwner = _findDuplicateOwner(vkName, excludeBindingId: id);
    final isSameAsToggle =
        KeymapKeyHelper.canonicalKey(_profile.toggleKey) ==
            KeymapKeyHelper.canonicalKey(vkName);

    _updateBinding(id, (b) {
      switch (target.kind) {
        case _CaptureKind.bindingKey:
          return b.copyWith(key: vkName);
        case _CaptureKind.dpadUp:
          return b.copyWith(up: vkName);
        case _CaptureKind.dpadDown:
          return b.copyWith(down: vkName);
        case _CaptureKind.dpadLeft:
          return b.copyWith(left: vkName);
        case _CaptureKind.dpadRight:
          return b.copyWith(right: vkName);
        case _CaptureKind.toggleKey:
          return b;
      }
    });

    setState(() => _captureTarget = null);

    if (isSameAsToggle) {
      _showHint('已绑定「$display」（注意：与映射总开关相同，建议调整总开关）', seconds: 4);
    } else if (duplicateOwner != null) {
      _showHint('已绑定「$display」（提示：与「$duplicateOwner」重复，可能互相覆盖）', seconds: 4);
    } else {
      _showHint('已绑定按键「$display」', seconds: 2);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    // Never intercept keys while typing in any TextField.
    if (_labelFocusNode.hasFocus || _newNameFocusNode.hasFocus) {
      if (_showNewModal &&
          event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        setState(() => _showNewModal = false);
        _editorFocusNode.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (event is! KeyDownEvent) {
      return _captureTarget != null
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }

    // 1. Press-to-bind capture mode takes highest priority.
    if (_captureTarget != null) {
      final vkName = KeymapKeyHelper.fromLogicalKey(event.logicalKey);
      if (vkName != null) {
        _applyCapturedKey(vkName);
      } else {
        _showHint('该按键暂不支持映射，请改按字母、数字、方向键或功能键', seconds: 2);
      }
      return KeyEventResult.handled;
    }

    // 2. Modal escape
    if (_showNewModal && event.logicalKey == LogicalKeyboardKey.escape) {
      setState(() => _showNewModal = false);
      return KeyEventResult.handled;
    }

    // 3. Ctrl+Z undo
    final ctrlHeld = HardwareKeyboard.instance.isControlPressed;
    if (ctrlHeld && event.logicalKey == LogicalKeyboardKey.keyZ) {
      _undo();
      return KeyEventResult.handled;
    }

    // 4. Delete selected node
    if ((event.logicalKey == LogicalKeyboardKey.delete ||
            event.logicalKey == LogicalKeyboardKey.backspace) &&
        _selectedId != null) {
      _deleteBinding(_selectedId!);
      return KeyEventResult.handled;
    }

    // 5. Escape deselects node
    if (event.logicalKey == LogicalKeyboardKey.escape && _selectedId != null) {
      _selectBinding(null);
      return KeyEventResult.handled;
    }

    // 6. Arrow keys nudge selected visual node for fine-grained alignment
    final sel = _selectedBinding;
    if (sel != null && sel.kind != KeymapBindingKind.keyRemap) {
      final step = HardwareKeyboard.instance.isShiftPressed ? 0.001 : 0.005;
      double dx = 0;
      double dy = 0;
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) dx = -step;
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) dx = step;
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) dy = -step;
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) dy = step;
      if (dx != 0 || dy != 0) {
        _updateBinding(sel.id, (b) {
          if (b.kind == KeymapBindingKind.swipe) {
            return b.copyWith(
              x1: (b.x1 + dx).clamp(_coordMin, _coordMax),
              y1: (b.y1 + dy).clamp(_coordMin, _coordMax),
              x2: (b.x2 + dx).clamp(_coordMin, _coordMax),
              y2: (b.y2 + dy).clamp(_coordMin, _coordMax),
            );
          }
          return b.copyWith(
            x: (b.x + dx).clamp(_coordMin, _coordMax),
            y: (b.y + dy).clamp(_coordMin, _coordMax),
          );
        });
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  /// Snaps candidate `(nx, ny)` against canvas center (0.5, 0.5) and other nodes.
  ({double x, double y, double? guideX, double? guideY}) _snapAndGuides(
    double nx,
    double ny,
    String excludeId, {
    Offset? extraPeerPoint,
  }) {
    final refXs = <double>[0.5];
    final refYs = <double>[0.5];
    for (final b in _profile.bindings) {
      if (b.id == excludeId || b.kind == KeymapBindingKind.keyRemap) continue;
      if (b.kind == KeymapBindingKind.swipe) {
        refXs.add(b.x1);
        refYs.add(b.y1);
        refXs.add(b.x2);
        refYs.add(b.y2);
      } else {
        refXs.add(b.x);
        refYs.add(b.y);
      }
    }
    if (extraPeerPoint != null) {
      refXs.add(extraPeerPoint.dx);
      refYs.add(extraPeerPoint.dy);
    }

    double outX = nx.clamp(_coordMin, _coordMax);
    double outY = ny.clamp(_coordMin, _coordMax);
    double? gx;
    double? gy;

    double bestDx = _guideThreshold;
    for (final rx in refXs) {
      final d = (outX - rx).abs();
      if (d < bestDx) {
        bestDx = d;
        gx = rx;
        if (d <= _snapThreshold) outX = rx;
      }
    }

    double bestDy = _guideThreshold;
    for (final ry in refYs) {
      final d = (outY - ry).abs();
      if (d < bestDy) {
        bestDy = d;
        gy = ry;
        if (d <= _snapThreshold) outY = ry;
      }
    }

    return (x: outX, y: outY, guideX: gx, guideY: gy);
  }

  Offset? _canvasGlobalToLocal(Offset globalPosition) {
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.globalToLocal(globalPosition);
  }

  void _beginDrag(
    String id,
    _DragHandle handle,
    DragStartDetails details,
    double canvasW,
    double canvasH,
  ) {
    final idx = _profile.bindings.indexWhere((b) => b.id == id);
    if (idx < 0) return;
    final b = _profile.bindings[idx];
    final localStart = _canvasGlobalToLocal(details.globalPosition);

    if (handle == _DragHandle.dpadRadius) {
      _dragGrabOffsetPx = Offset.zero;
      if (localStart != null && canvasH > 0) {
        final centerPx = Offset(b.x * canvasW, b.y * canvasH);
        _dragRadiusGrabOffset =
            b.radius - ((localStart - centerPx).distance / canvasH);
      } else {
        _dragRadiusGrabOffset = 0.0;
      }
    } else {
      _dragRadiusGrabOffset = 0.0;
      final Offset anchorPx = switch (handle) {
        _DragHandle.swipeStart => Offset(b.x1 * canvasW, b.y1 * canvasH),
        _DragHandle.swipeEnd => Offset(b.x2 * canvasW, b.y2 * canvasH),
        _ => Offset(b.x * canvasW, b.y * canvasH),
      };
      _dragGrabOffsetPx =
          localStart != null ? (anchorPx - localStart) : Offset.zero;
    }

    _preDragProfile = _profile.deepCopy();
    setState(() {
      _draggingId = id;
      _dragHandle = handle;
      _selectedId = id;
      _captureTarget = null;
      _syncInspectorLabel();
    });
    _editorFocusNode.requestFocus();
  }

  void _updateDrag(
    String id,
    _DragHandle handle,
    DragUpdateDetails details,
    double canvasW,
    double canvasH,
  ) {
    if (canvasW <= 0 || canvasH <= 0) return;
    if (_draggingId == null || _draggingId != id) return;
    final localNow = _canvasGlobalToLocal(details.globalPosition);
    if (localNow == null) return;
    final idx = _profile.bindings.indexWhere((b) => b.id == id);
    if (idx < 0) return;
    final b = _profile.bindings[idx];

    if (handle == _DragHandle.dpadRadius) {
      final centerPx = Offset(b.x * canvasW, b.y * canvasH);
      final nextR =
          (((localNow - centerPx).distance / canvasH) + _dragRadiusGrabOffset)
              .clamp(0.04, 0.28);
      final updated = List<KeymapBindingModel>.from(_profile.bindings);
      updated[idx] = b.copyWith(radius: nextR);
      setState(() {
        _profile = _profile.copyWith(bindings: updated);
        _guideX = null;
        _guideY = null;
        _dragReadoutNorm = Offset(b.x, b.y);
        _dragReadoutRadius = nextR;
      });
      return;
    }

    // Compute exact unsnapped target center in stationary canvas coordinates.
    final rawCenterPx = localNow + _dragGrabOffsetPx;
    final rawNx = rawCenterPx.dx / canvasW;
    final rawNy = rawCenterPx.dy / canvasH;
    final skipSnap = HardwareKeyboard.instance.isShiftPressed;

    ({double x, double y, double? guideX, double? guideY}) resolveTarget({
      Offset? extraPeerPoint,
    }) {
      if (skipSnap) {
        return (
          x: rawNx.clamp(_coordMin, _coordMax),
          y: rawNy.clamp(_coordMin, _coordMax),
          guideX: null,
          guideY: null,
        );
      }
      return _snapAndGuides(
        rawNx,
        rawNy,
        id,
        extraPeerPoint: extraPeerPoint,
      );
    }

    if (handle == _DragHandle.swipeStart) {
      final target = resolveTarget(extraPeerPoint: Offset(b.x2, b.y2));
      final updated = List<KeymapBindingModel>.from(_profile.bindings);
      updated[idx] = b.copyWith(x1: target.x, y1: target.y);
      setState(() {
        _profile = _profile.copyWith(bindings: updated);
        _guideX = target.guideX;
        _guideY = target.guideY;
        _dragReadoutNorm = Offset(target.x, target.y);
        _dragReadoutRadius = null;
      });
      return;
    }

    if (handle == _DragHandle.swipeEnd) {
      final target = resolveTarget(extraPeerPoint: Offset(b.x1, b.y1));
      final updated = List<KeymapBindingModel>.from(_profile.bindings);
      updated[idx] = b.copyWith(x2: target.x, y2: target.y);
      setState(() {
        _profile = _profile.copyWith(bindings: updated);
        _guideX = target.guideX;
        _guideY = target.guideY;
        _dragReadoutNorm = Offset(target.x, target.y);
        _dragReadoutRadius = null;
      });
      return;
    }

    // Tap / RepeatTap / Dpad body drag
    final target = resolveTarget();
    final updated = List<KeymapBindingModel>.from(_profile.bindings);
    updated[idx] = b.copyWith(x: target.x, y: target.y);
    setState(() {
      _profile = _profile.copyWith(bindings: updated);
      _guideX = target.guideX;
      _guideY = target.guideY;
      _dragReadoutNorm = Offset(target.x, target.y);
      _dragReadoutRadius = null;
    });
  }

  void _endDrag() {
    if (_preDragProfile != null && _preDragProfile != _profile) {
      _pushUndo(_preDragProfile);
    }
    _preDragProfile = null;
    _dragGrabOffsetPx = Offset.zero;
    _dragRadiusGrabOffset = 0.0;
    setState(() {
      _draggingId = null;
      _dragHandle = null;
      _guideX = null;
      _guideY = null;
      _dragReadoutNorm = null;
      _dragReadoutRadius = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;

    return Focus(
      focusNode: _editorFocusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Container(
        color: p.surfaceBg,
        child: Column(
          children: [
            _buildTopBar(p),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Center(
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: _buildCanvasArea(p),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(Win11Palette p) {
    final profileOptions = <Win11DropdownOption<String>>[];
    final seenPaths = <String>{};
    for (final path in widget.profileFiles) {
      if (seenPaths.add(path)) {
        final base = KeymapProfileModel.fileBaseName(path);
        final friendly = base.toLowerCase() == 'arknights'
            ? '明日方舟默认 (arknights)'
            : base;
        profileOptions.add(Win11DropdownOption<String>(
          value: path,
          label: friendly,
        ));
      }
    }
    if (_newFileName != null) {
      final tempVal = '__new__:$_newFileName';
      profileOptions.insert(
        0,
        Win11DropdownOption<String>(
          value: tempVal,
          label: '${_profile.name}（新建未保存）',
        ),
      );
    } else if (widget.activeProfilePath.isNotEmpty &&
        !seenPaths.contains(widget.activeProfilePath)) {
      profileOptions.insert(
        0,
        Win11DropdownOption<String>(
          value: widget.activeProfilePath,
          label: KeymapProfileModel.fileBaseName(widget.activeProfilePath),
        ),
      );
    }
    if (profileOptions.isEmpty) {
      profileOptions.add(
        Win11DropdownOption<String>(
          value: widget.activeProfilePath,
          label: _profile.name,
        ),
      );
    }

    final dropdownValue = _newFileName != null
        ? '__new__:$_newFileName'
        : (profileOptions.any((o) => o.value == widget.activeProfilePath)
            ? widget.activeProfilePath
            : profileOptions.first.value);

    final isCapturingToggle = _captureTarget?.kind == _CaptureKind.toggleKey;

    return Container(
      decoration: BoxDecoration(
        color: p.chrome,
        border: Border(bottom: BorderSide(color: p.divider)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Row 1: Profile management + HUD toggle & opacity + Undo / Cancel / Save
          Container(
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.divider)),
            ),
            child: Row(
              children: [
                Icon(Icons.tune_rounded, size: 15, color: p.accent),
                const SizedBox(width: 6),
                Text(
                  '方案',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: p.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                Win11Dropdown<String>(
                  palette: p,
                  value: dropdownValue,
                  options: profileOptions,
                  onChanged: (val) {
                    if (val.startsWith('__new__:')) return;
                    setState(() => _newFileName = null);
                    widget.onSelectProfileFile(val);
                  },
                ),
                const SizedBox(width: 6),
                _ToolbarChipButton(
                  palette: p,
                  icon: Icons.note_add_outlined,
                  label: '新建',
                  onTap: _openNewProfileModal,
                ),
                const SizedBox(width: 4),
                _ToolbarChipButton(
                  palette: p,
                  icon: Icons.restart_alt_rounded,
                  label: '恢复默认',
                  onTap: _restoreArknightsDefault,
                ),
                _barDivider(p),
                // HUD visibility + compact opacity slider
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '游玩显示键位提示',
                          style: TextStyle(fontSize: 12, color: p.textPrimary),
                        ),
                        const SizedBox(width: 8),
                        Win11ToggleSwitch(
                          palette: p,
                          value: _hudVisible,
                          onChanged: (v) {
                            setState(() => _hudVisible = v);
                            widget.onHudConfigChanged(_hudVisible, _hudOpacity);
                          },
                        ),
                        const SizedBox(width: 10),
                        Opacity(
                          opacity: _hudVisible ? 1.0 : 0.45,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '透明度',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: p.textSecondary,
                                ),
                              ),
                              const SizedBox(width: 6),
                              _Win11CompactSlider(
                                palette: p,
                                value: _hudOpacity,
                                min: 0.20,
                                max: 0.90,
                                width: 82,
                                enabled: _hudVisible,
                                onChanged: (v) {
                                  final rounded = (v * 20).round() / 20.0;
                                  setState(() => _hudOpacity = rounded);
                                  widget.onHudConfigChanged(
                                      _hudVisible, _hudOpacity);
                                },
                              ),
                              const SizedBox(width: 5),
                              SizedBox(
                                width: 32,
                                child: Text(
                                  '${(_hudOpacity * 100).round()}%',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: p.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _ToolbarChipButton(
                  palette: p,
                  icon: Icons.undo_rounded,
                  label: '撤销',
                  enabled: _undoStack.isNotEmpty,
                  onTap: _undo,
                ),
                const SizedBox(width: 6),
                Win11Button(
                  palette: p,
                  label: '取消',
                  onTap: widget.onCancel,
                ),
                const SizedBox(width: 6),
                Win11Button(
                  palette: p,
                  label: '保存并生效',
                  accent: true,
                  onTap: () => widget.onSave(_profile.deepCopy(), _newFileName),
                ),
              ],
            ),
          ),

          // Row 2: Quick-add node buttons + Toggle hotkey + Friendly usage hint
          Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '添加控件',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: p.textSecondary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _ToolbarChipButton(
                          palette: p,
                          icon: Icons.touch_app_outlined,
                          label: '+ 点击',
                          onTap: () => _addBinding(KeymapBindingKind.tap),
                        ),
                        const SizedBox(width: 5),
                        _ToolbarChipButton(
                          palette: p,
                          icon: Icons.bolt_rounded,
                          label: '+ 连点',
                          onTap: () => _addBinding(KeymapBindingKind.repeatTap),
                        ),
                        const SizedBox(width: 5),
                        _ToolbarChipButton(
                          palette: p,
                          icon: Icons.swipe_right_alt_rounded,
                          label: '+ 滑动',
                          onTap: () => _addBinding(KeymapBindingKind.swipe),
                        ),
                        const SizedBox(width: 5),
                        _ToolbarChipButton(
                          palette: p,
                          icon: Icons.control_camera_rounded,
                          label: '+ 摇杆',
                          onTap: () => _addBinding(KeymapBindingKind.dpad),
                        ),
                        const SizedBox(width: 5),
                        _ToolbarChipButton(
                          palette: p,
                          icon: Icons.arrow_back_rounded,
                          label: '+ 返回键',
                          onTap: () => _addBinding(KeymapBindingKind.keyRemap),
                        ),
                        _barDivider(p),
                        _ToolbarChipButton(
                          palette: p,
                          icon: Icons.keyboard_alt_outlined,
                          label: isCapturingToggle
                              ? '总开关: 请按键...'
                              : '总开关: ${KeymapKeyHelper.displayLabel(_profile.toggleKey)}',
                          highlighted: isCapturingToggle,
                          onTap: () {
                            setState(() {
                              _captureTarget = isCapturingToggle
                                  ? null
                                  : const _CaptureTarget(
                                      _CaptureKind.toggleKey);
                            });
                            _editorFocusNode.requestFocus();
                          },
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '拖动定位(按住 Shift 精细微调) · 点键帽改键 · Ctrl+Z 撤销',
                  style: TextStyle(fontSize: 11, color: p.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _barDivider(Win11Palette p) {
    return Container(
      width: 1,
      height: 18,
      margin: const EdgeInsets.symmetric(horizontal: 10),
      color: p.divider,
    );
  }

  Widget _buildCanvasArea(Win11Palette p) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF101010),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.outerBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final canvasW = constraints.maxWidth;
          final canvasH = constraints.maxHeight;
          final keyRemaps = _profile.bindings
              .where((b) => b.kind == KeymapBindingKind.keyRemap)
              .toList();
          final swipes = _profile.bindings
              .where((b) => b.kind == KeymapBindingKind.swipe)
              .toList();
          final dpads = _profile.bindings
              .where((b) => b.kind == KeymapBindingKind.dpad)
              .toList();
          final pointNodes = _profile.bindings
              .where((b) =>
                  b.kind == KeymapBindingKind.tap ||
                  b.kind == KeymapBindingKind.repeatTap)
              .toList();

          final sel = _selectedBinding;
          final dockInspectorRight = sel != null &&
              sel.kind != KeymapBindingKind.keyRemap &&
              (sel.kind == KeymapBindingKind.swipe ? sel.x1 : sel.x) < 0.45 &&
              (sel.kind == KeymapBindingKind.swipe ? sel.y1 : sel.y) > 0.48;

          return Stack(
            key: _canvasKey,
            clipBehavior: Clip.hardEdge,
            children: [
              // Layer 1: Live SHM Texture / Snapshot / Dark grid fallback
              Positioned.fill(
                key: const ValueKey('canvas_bg'),
                child: _buildCanvasBackground(p),
              ),

              // Layer 2: Subtle scrim & click-to-deselect background
              Positioned.fill(
                key: const ValueKey('canvas_scrim'),
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () {
                    if (_captureTarget != null) {
                      setState(() => _captureTarget = null);
                    } else if (_selectedId != null) {
                      _selectBinding(null);
                    }
                    _editorFocusNode.requestFocus();
                  },
                  child: Container(color: const Color(0x28000000)),
                ),
              ),

              // Layer 3: Smart crosshair alignment guides while dragging
              if (_guideX != null || _guideY != null)
                Positioned.fill(
                  key: const ValueKey('canvas_guides'),
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _AlignmentGuidesPainter(
                        guideX: _guideX,
                        guideY: _guideY,
                        accentColor: p.accent,
                      ),
                    ),
                  ),
                ),

              // Layer 4: Swipe directional arrows (painted behind handles)
              if (swipes.isNotEmpty)
                Positioned.fill(
                  key: const ValueKey('canvas_swipe_arrows'),
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _SwipeArrowsPainter(
                        swipes: swipes,
                        selectedId: _selectedId,
                        accentColor: p.accent,
                      ),
                    ),
                  ),
                ),

              // Layer 5: Dpad nodes (behind tap buttons so taps stay easy to grab)
              for (final dpad in dpads)
                _buildDpadNode(p, dpad, canvasW, canvasH),

              // Layer 6: Swipe start/end draggable handles
              for (final swipe in swipes) ...[
                _buildSwipeHandle(p, swipe, isStart: true, canvasW: canvasW, canvasH: canvasH),
                _buildSwipeHandle(p, swipe, isStart: false, canvasW: canvasW, canvasH: canvasH),
              ],

              // Layer 7: Tap & RepeatTap nodes
              for (final node in pointNodes)
                _buildPointNode(p, node, canvasW, canvasH),

              // Layer 8: Floating system-key chips (`key_remap`, e.g. Esc -> 返回)
              if (keyRemaps.isNotEmpty)
                Positioned(
                  key: const ValueKey('key_remaps'),
                  left: 12,
                  top: 12,
                  child: _buildKeyRemapStrip(p, keyRemaps),
                ),

              // Layer 8.5: Friendly empty-profile guide when no bindings exist yet
              if (_profile.bindings.isEmpty && !_showNewModal)
                Positioned.fill(
                  key: const ValueKey('empty_guide'),
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xCC1E1E1E),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: const Color(0x30FFFFFF)),
                        ),
                        child: const Text(
                          '当前方案暂无键位，点击上方「+ 点击」「+ 连点」「+ 滑动」「+ 摇杆」开始添加',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFFE6E6E6),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // Layer 9: Drag coordinate / radius readout pill
              if (_dragReadoutNorm != null)
                Positioned(
                  key: const ValueKey('drag_readout'),
                  right: 12,
                  top: 12,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC181818),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: p.accent.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Text(
                        _dragHandle == _DragHandle.dpadRadius &&
                                _dragReadoutRadius != null
                            ? '摇杆半径: ${(_dragReadoutRadius! * 100).toStringAsFixed(1)}%'
                            : '坐标 X: ${(_dragReadoutNorm!.dx * 100).toStringAsFixed(1)}%   Y: ${(_dragReadoutNorm!.dy * 100).toStringAsFixed(1)}%',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Color(0xFFF3F3F3),
                        ),
                      ),
                    ),
                  ),
                ),

              // Layer 10: Key-capture prompt or status banner at top-center
              if (_captureTarget != null || _hintBanner != null)
                Positioned(
                  key: const ValueKey('hint_banner'),
                  top: 12,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: _captureTarget != null
                              ? p.accent
                              : const Color(0xD9202020),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: _captureTarget != null
                                ? p.accent
                                : const Color(0x28FFFFFF),
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x50000000),
                              blurRadius: 14,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Text(
                          _captureTarget != null
                              ? _capturePromptText(_captureTarget!)
                              : _hintBanner!,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: _captureTarget != null
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: _captureTarget != null
                                ? p.accentText
                                : const Color(0xFFF3F3F3),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // Layer 11: Compact floating inspector card (only when a node is selected)
              if (sel != null)
                Positioned(
                  key: const ValueKey('inspector'),
                  left: dockInspectorRight ? null : 12,
                  right: dockInspectorRight ? 12 : null,
                  bottom: 12,
                  child: _buildInspectorCard(p, sel),
                ),

              // Layer 12: Inline "新建方案" Win11 modal card
              if (_showNewModal)
                Positioned.fill(
                  key: const ValueKey('new_modal'),
                  child: Container(
                    color: p.dimBackdrop,
                    alignment: Alignment.center,
                    child: _buildNewProfileModal(p),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  String _capturePromptText(_CaptureTarget target) {
    switch (target.kind) {
      case _CaptureKind.toggleKey:
        return '请按下要设为「按键映射总开关」的键盘按键（点击空白处取消）';
      case _CaptureKind.dpadUp:
        return '请按下摇杆「上 (↑)」方向键（点击空白处取消）';
      case _CaptureKind.dpadDown:
        return '请按下摇杆「下 (↓)」方向键（点击空白处取消）';
      case _CaptureKind.dpadLeft:
        return '请按下摇杆「左 (←)」方向键（点击空白处取消）';
      case _CaptureKind.dpadRight:
        return '请按下摇杆「右 (→)」方向键（点击空白处取消）';
      case _CaptureKind.bindingKey:
        return '请按下要绑定的键盘按键（点击空白处取消）';
    }
  }

  Widget _buildCanvasBackground(Win11Palette p) {
    if (widget.liveTextureId != null && widget.liveTextureId! >= 0) {
      return SizedBox.expand(
        child: Texture(
          textureId: widget.liveTextureId!,
          filterQuality: FilterQuality.medium,
        ),
      );
    }
    if (widget.fallbackImage != null) {
      return SizedBox.expand(
        child: RawImage(
          image: widget.fallbackImage,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.medium,
        ),
      );
    }
    return CustomPaint(
      painter: _GridCanvasPainter(isDark: p.isDark),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.videogame_asset_outlined,
              size: 36,
              color: p.textSecondary.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 8),
            Text(
              '16:9 键位画布（启动游戏后自动叠加实时画面）',
              style: TextStyle(
                fontSize: 12.5,
                color: p.textSecondary.withValues(alpha: 0.75),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPointNode(
    Win11Palette p,
    KeymapBindingModel node,
    double canvasW,
    double canvasH,
  ) {
    final isSelected = _selectedId == node.id;
    final isCapturing = _captureTarget?.bindingId == node.id &&
        _captureTarget?.kind == _CaptureKind.bindingKey;
    final isRepeat = node.kind == KeymapBindingKind.repeatTap;
    final isDragging = _draggingId == node.id;

    final keyText = isCapturing ? '...' : node.primaryKeyLabel;
    final gpText = GamepadButtonOption.shortLabelFor(node.gamepad);
    final badgeW = keyText.length >= 3 ? 58.0 : 44.0;
    const badgeH = 44.0;
    const outerW = 96.0;
    const outerH = 74.0;

    final cx = node.x * canvasW;
    final cy = node.y * canvasH;

    return Positioned(
      key: ValueKey('point_${node.id}'),
      left: cx - outerW / 2,
      top: cy - badgeH / 2 - 4,
      width: outerW,
      height: outerH,
      child: _HoverableNodeShell(
        selected: isSelected,
        onDelete: () => _deleteBinding(node.id),
        badgeWidth: badgeW,
        child: MouseRegion(
          cursor: isDragging
              ? SystemMouseCursors.grabbing
              : SystemMouseCursors.grab,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            dragStartBehavior: DragStartBehavior.down,
            onTap: () {
              if (isSelected && !isCapturing) {
                setState(() {
                  _captureTarget = _CaptureTarget(
                    _CaptureKind.bindingKey,
                    bindingId: node.id,
                  );
                });
                _editorFocusNode.requestFocus();
              } else {
                _selectBinding(node.id);
              }
            },
            onPanStart: (d) =>
                _beginDrag(node.id, _DragHandle.body, d, canvasW, canvasH),
            onPanUpdate: (d) =>
                _updateDrag(node.id, _DragHandle.body, d, canvasW, canvasH),
            onPanEnd: (_) => _endDrag(),
            onPanCancel: _endDrag,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 4),
                Container(
                  width: badgeW,
                  height: badgeH,
                  decoration: BoxDecoration(
                    color: isCapturing
                        ? p.accent.withValues(alpha: 0.92)
                        : (isDragging
                            ? const Color(0x881B2830)
                            : (isSelected
                                ? const Color(0xE01B2830)
                                : const Color(0xCC1C1C1C))),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: isCapturing
                          ? const Color(0xFFFFFFFF)
                          : (isSelected
                              ? p.accent
                              : (isRepeat
                                  ? p.warning.withValues(alpha: 0.85)
                                  : const Color(0xCCFFFFFF))),
                      width: isSelected || isCapturing ? 2.2 : 1.5,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: isSelected
                            ? p.accent.withValues(alpha: 0.35)
                            : const Color(0x70000000),
                        blurRadius: isSelected ? 12 : 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      if (isRepeat && !isCapturing)
                        Positioned(
                          top: 3,
                          right: 6,
                          child: Icon(
                            Icons.bolt_rounded,
                            size: 11,
                            color: p.warning,
                          ),
                        ),
                      Text(
                        keyText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: keyText.length >= 3 ? 11.5 : 14,
                          fontWeight: FontWeight.w600,
                          color: isCapturing
                              ? p.accentText
                              : (node.primaryKeyLabel == '未设'
                                  ? const Color(0xFF9D9D9D)
                                  : const Color(0xFFFFFFFF)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: const Color(0xCC141414),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: isSelected
                          ? p.accent.withValues(alpha: 0.65)
                          : const Color(0x33FFFFFF),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    gpText.isNotEmpty
                        ? '${node.displayCaption} · $gpText'
                        : (isRepeat
                            ? '${node.displayCaption} ${node.intervalMs}ms'
                            : node.displayCaption),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: Color(0xFFF0F0F0),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSwipeHandle(
    Win11Palette p,
    KeymapBindingModel swipe, {
    required bool isStart,
    required double canvasW,
    required double canvasH,
  }) {
    final isSelected = _selectedId == swipe.id;
    final isCapturing = isStart &&
        _captureTarget?.bindingId == swipe.id &&
        _captureTarget?.kind == _CaptureKind.bindingKey;

    final nx = isStart ? swipe.x1 : swipe.x2;
    final ny = isStart ? swipe.y1 : swipe.y2;
    final handle = isStart ? _DragHandle.swipeStart : _DragHandle.swipeEnd;
    final keyText = isCapturing ? '...' : swipe.primaryKeyLabel;
    final size = isStart ? 42.0 : 30.0;
    final outerW = isStart ? 92.0 : 48.0;
    final outerH = isStart ? 68.0 : 46.0;

    return Positioned(
      key: ValueKey('${isStart ? 'swipe_start' : 'swipe_end'}_${swipe.id}'),
      left: nx * canvasW - outerW / 2,
      top: ny * canvasH - size / 2 - 4,
      width: outerW,
      height: outerH,
      child: _HoverableNodeShell(
        selected: isSelected && isStart,
        showDelete: isStart,
        onDelete: () => _deleteBinding(swipe.id),
        badgeWidth: size,
        outerWidth: outerW,
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            dragStartBehavior: DragStartBehavior.down,
            onTap: () {
              if (isStart && isSelected && !isCapturing) {
                setState(() {
                  _captureTarget = _CaptureTarget(
                    _CaptureKind.bindingKey,
                    bindingId: swipe.id,
                  );
                });
                _editorFocusNode.requestFocus();
              } else {
                _selectBinding(swipe.id);
              }
            },
            onPanStart: (d) =>
                _beginDrag(swipe.id, handle, d, canvasW, canvasH),
            onPanUpdate: (d) =>
                _updateDrag(swipe.id, handle, d, canvasW, canvasH),
            onPanEnd: (_) => _endDrag(),
            onPanCancel: _endDrag,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 4),
                Container(
                  width: size,
                  height: size,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isCapturing
                        ? p.accent
                        : (isStart
                            ? const Color(0xD91E2A33)
                            : const Color(0xD9202020)),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isCapturing
                          ? const Color(0xFFFFFFFF)
                          : (isSelected
                              ? p.accent
                              : const Color(0xDDFFFFFF)),
                      width: isSelected ? 2.2 : 1.5,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x66000000),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Text(
                    isStart ? keyText : '终',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: isStart
                          ? (keyText.length >= 3 ? 10.5 : 12.0)
                          : 10.5,
                      fontWeight: FontWeight.w600,
                      color: isCapturing
                          ? p.accentText
                          : const Color(0xFFFFFFFF),
                    ),
                  ),
                ),
                if (isStart) ...[
                  const SizedBox(height: 3),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: const Color(0xCC141414),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '${swipe.displayCaption} · 起',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        color: Color(0xFFF0F0F0),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDpadNode(
    Win11Palette p,
    KeymapBindingModel dpad,
    double canvasW,
    double canvasH,
  ) {
    final isSelected = _selectedId == dpad.id;
    final radiusPx = (dpad.radius * canvasH).clamp(36.0, canvasH * 0.38);
    final diameter = radiusPx * 2;
    final cx = dpad.x * canvasW;
    final cy = dpad.y * canvasH;

    Widget dirBadge(String? keyVal, _CaptureKind capKind, Alignment align) {
      final capturing =
          _captureTarget?.bindingId == dpad.id && _captureTarget?.kind == capKind;
      return Align(
        alignment: align,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () {
                setState(() {
                  _selectedId = dpad.id;
                  _captureTarget = _CaptureTarget(capKind, bindingId: dpad.id);
                  _syncInspectorLabel();
                });
                _editorFocusNode.requestFocus();
              },
              child: Container(
                constraints: const BoxConstraints(minWidth: 22, minHeight: 20),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: capturing ? p.accent : const Color(0xCC1C1C1C),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: capturing
                        ? const Color(0xFFFFFFFF)
                        : const Color(0x88FFFFFF),
                    width: 1,
                  ),
                ),
                child: Text(
                  capturing ? '?' : KeymapKeyHelper.displayLabel(keyVal),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: capturing ? p.accentText : const Color(0xFFFFFFFF),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Positioned(
      key: ValueKey('dpad_${dpad.id}'),
      left: cx - radiusPx,
      top: cy - radiusPx,
      width: diameter,
      height: diameter,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Main draggable Dpad circle
          Positioned.fill(
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: GestureDetector(
                dragStartBehavior: DragStartBehavior.down,
                onTap: () => _selectBinding(dpad.id),
                onPanStart: (d) =>
                    _beginDrag(dpad.id, _DragHandle.body, d, canvasW, canvasH),
                onPanUpdate: (d) => _updateDrag(
                  dpad.id,
                  _DragHandle.body,
                  d,
                  canvasW,
                  canvasH,
                ),
                onPanEnd: (_) => _endDrag(),
                onPanCancel: _endDrag,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isSelected
                        ? p.accent.withValues(alpha: 0.16)
                        : const Color(0x40181818),
                    border: Border.all(
                      color: isSelected
                          ? p.accent
                          : const Color(0xB3FFFFFF),
                      width: isSelected ? 2.0 : 1.4,
                    ),
                  ),
                  child: Stack(
                    children: [
                      // Center stick dot
                      Center(
                        child: Container(
                          width: 24,
                          height: 24,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: const Color(0xBB181818),
                            border: Border.all(
                              color: isSelected
                                  ? p.accent
                                  : const Color(0x80FFFFFF),
                            ),
                          ),
                          child: Icon(
                            Icons.open_with_rounded,
                            size: 13,
                            color: isSelected
                                ? p.accent
                                : const Color(0xFFDCDCDC),
                          ),
                        ),
                      ),
                      dirBadge(dpad.up, _CaptureKind.dpadUp, Alignment.topCenter),
                      dirBadge(dpad.down, _CaptureKind.dpadDown, Alignment.bottomCenter),
                      dirBadge(dpad.left, _CaptureKind.dpadLeft, Alignment.centerLeft),
                      dirBadge(dpad.right, _CaptureKind.dpadRight, Alignment.centerRight),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Delete button (top-right rim)
          if (isSelected)
            Positioned(
              right: 2,
              top: 2,
              child: _MiniDeleteDot(onTap: () => _deleteBinding(dpad.id)),
            ),

          // Smooth radius resize handle (bottom-right rim)
          Positioned(
            right: radiusPx * (1 - 0.707) - 9,
            bottom: radiusPx * (1 - 0.707) - 9,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              child: GestureDetector(
                dragStartBehavior: DragStartBehavior.down,
                onPanStart: (d) => _beginDrag(
                  dpad.id,
                  _DragHandle.dpadRadius,
                  d,
                  canvasW,
                  canvasH,
                ),
                onPanUpdate: (d) => _updateDrag(
                  dpad.id,
                  _DragHandle.dpadRadius,
                  d,
                  canvasW,
                  canvasH,
                ),
                onPanEnd: (_) => _endDrag(),
                onPanCancel: _endDrag,
                child: Container(
                  width: 18,
                  height: 18,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: p.accent,
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0xFFFFFFFF), width: 1.5),
                  ),
                  child: Icon(
                    Icons.unfold_more_rounded,
                    size: 11,
                    color: p.accentText,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKeyRemapStrip(
    Win11Palette p,
    List<KeymapBindingModel> keyRemaps,
  ) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: keyRemaps.map((b) {
        final isSelected = _selectedId == b.id;
        final isCapturing = _captureTarget?.bindingId == b.id &&
            _captureTarget?.kind == _CaptureKind.bindingKey;
        final gp = GamepadButtonOption.shortLabelFor(b.gamepad);

        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () {
              if (isSelected && !isCapturing) {
                setState(() {
                  _captureTarget = _CaptureTarget(
                    _CaptureKind.bindingKey,
                    bindingId: b.id,
                  );
                });
                _editorFocusNode.requestFocus();
              } else {
                _selectBinding(b.id);
              }
            },
            onDoubleTap: () => _selectBinding(b.id, startCapture: true),
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: isCapturing
                    ? p.accent
                    : (isSelected
                        ? const Color(0xE61F2D36)
                        : const Color(0xCC202020)),
                borderRadius: BorderRadius.circular(15),
                border: Border.all(
                  color: isCapturing
                      ? const Color(0xFFFFFFFF)
                      : (isSelected ? p.accent : const Color(0x55FFFFFF)),
                  width: isSelected ? 1.6 : 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.arrow_back_rounded,
                    size: 13,
                    color: isCapturing ? p.accentText : p.accent,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    isCapturing
                        ? '请按键盘...'
                        : '${b.primaryKeyLabel} · ${b.displayCaption}${gp.isNotEmpty ? ' ($gp)' : ''}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: isCapturing
                          ? p.accentText
                          : const Color(0xFFF3F3F3),
                    ),
                  ),
                  if (isSelected) ...[
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () => _deleteBinding(b.id),
                      child: Icon(
                        Icons.close_rounded,
                        size: 13,
                        color: isCapturing
                            ? p.accentText
                            : const Color(0xFFD0D0D0),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildInspectorCard(Win11Palette p, KeymapBindingModel sel) {
    final isCapturingKey = _captureTarget?.bindingId == sel.id &&
        _captureTarget?.kind == _CaptureKind.bindingKey;

    final coordText = switch (sel.kind) {
      KeymapBindingKind.tap ||
      KeymapBindingKind.repeatTap ||
      KeymapBindingKind.dpad =>
        '${(sel.x * 100).toStringAsFixed(1)}%, ${(sel.y * 100).toStringAsFixed(1)}%',
      KeymapBindingKind.swipe =>
        '(${(sel.x1 * 100).round()}%,${(sel.y1 * 100).round()}%) → (${(sel.x2 * 100).round()}%,${(sel.y2 * 100).round()}%)',
      KeymapBindingKind.keyRemap => '系统键码 ${sel.linuxCode}',
    };

    // Build Android Linux keycode dropdown options, keeping any custom loaded code.
    final linuxOptions = <Win11DropdownOption<int>>[
      for (final preset in AndroidLinuxKeyCode.presets)
        Win11DropdownOption<int>(value: preset.code, label: preset.label),
      if (!AndroidLinuxKeyCode.presets.any((e) => e.code == sel.linuxCode))
        Win11DropdownOption<int>(
          value: sel.linuxCode,
          label: AndroidLinuxKeyCode.labelForCode(sel.linuxCode),
        ),
    ];

    return Container(
      width: 316,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.cardBg.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.outerBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x75000000),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: kind badge + coord + delete button
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  sel.kind.displayLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: p.accent,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  coordText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: p.textSecondary),
                ),
              ),
              _ToolbarChipButton(
                palette: p,
                icon: Icons.delete_outline_rounded,
                label: '删除',
                danger: true,
                onTap: () => _deleteBinding(sel.id),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Name / Label input
          _inspectorRow(
            p,
            label: '名称',
            child: Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: p.ctrlBg,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: p.ctrlBorder),
              ),
              child: TextField(
                controller: _labelController,
                focusNode: _labelFocusNode,
                style: TextStyle(fontSize: 12, color: p.textPrimary),
                cursorColor: p.accent,
                decoration: InputDecoration(
                  isCollapsed: true,
                  border: InputBorder.none,
                  hintText: '例如：暂停、技能、撤退',
                  hintStyle: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
                onChanged: (val) {
                  if (_syncingLabelText) return;
                  _updateBinding(
                    sel.id,
                    (b) => val.trim().isEmpty
                        ? b.copyWith(clearLabel: true)
                        : b.copyWith(label: val),
                    recordUndo: false,
                  );
                },
                onSubmitted: (_) => _editorFocusNode.requestFocus(),
              ),
            ),
          ),
          const SizedBox(height: 8),

          // Keyboard key binding
          if (sel.kind != KeymapBindingKind.dpad)
            _inspectorRow(
              p,
              label: '键盘按键',
              child: Row(
                children: [
                  Expanded(
                    child: _ToolbarChipButton(
                      palette: p,
                      icon: Icons.keyboard_outlined,
                      label: isCapturingKey
                          ? '请按下按键...'
                          : (sel.key != null
                              ? '${KeymapKeyHelper.displayLabel(sel.key)}（点击改键）'
                              : '点击后按键盘绑定'),
                      highlighted: isCapturingKey,
                      expand: true,
                      onTap: () {
                        setState(() {
                          _captureTarget = isCapturingKey
                              ? null
                              : _CaptureTarget(
                                  _CaptureKind.bindingKey,
                                  bindingId: sel.id,
                                );
                        });
                        _editorFocusNode.requestFocus();
                      },
                    ),
                  ),
                  if (sel.key != null) ...[
                    const SizedBox(width: 6),
                    _ToolbarChipButton(
                      palette: p,
                      label: '清除',
                      onTap: () => _updateBinding(
                        sel.id,
                        (b) => b.copyWith(clearKey: true),
                      ),
                    ),
                  ],
                ],
              ),
            )
          else
            _inspectorRow(
              p,
              label: '方向按键',
              child: Row(
                children: [
                  _dpadMiniKeyBtn(p, sel, '上', sel.up, _CaptureKind.dpadUp),
                  const SizedBox(width: 4),
                  _dpadMiniKeyBtn(p, sel, '下', sel.down, _CaptureKind.dpadDown),
                  const SizedBox(width: 4),
                  _dpadMiniKeyBtn(p, sel, '左', sel.left, _CaptureKind.dpadLeft),
                  const SizedBox(width: 4),
                  _dpadMiniKeyBtn(p, sel, '右', sel.right, _CaptureKind.dpadRight),
                ],
              ),
            ),
          const SizedBox(height: 8),

          // Gamepad binding
          if (sel.kind != KeymapBindingKind.dpad)
            _inspectorRow(
              p,
              label: '手柄按键',
              child: Align(
                alignment: Alignment.centerLeft,
                child: Win11Dropdown<String?>(
                  palette: p,
                  value: GamepadButtonOption.normalize(sel.gamepad),
                  options: GamepadButtonOption.all
                      .map((o) => Win11DropdownOption<String?>(
                            value: o.value,
                            label: o.label,
                          ))
                      .toList(),
                  onChanged: (val) => _updateBinding(
                    sel.id,
                    (b) => val == null
                        ? b.copyWith(clearGamepad: true)
                        : b.copyWith(gamepad: val),
                  ),
                ),
              ),
            )
          else
            _inspectorRow(
              p,
              label: '手柄摇杆',
              child: Align(
                alignment: Alignment.centerLeft,
                child: Win11Dropdown<GamepadStick?>(
                  palette: p,
                  value: sel.gamepadStick,
                  options: const [
                    Win11DropdownOption<GamepadStick?>(
                      value: null,
                      label: '未绑定摇杆',
                    ),
                    Win11DropdownOption<GamepadStick?>(
                      value: GamepadStick.leftStick,
                      label: '左摇杆 (LS)',
                    ),
                    Win11DropdownOption<GamepadStick?>(
                      value: GamepadStick.rightStick,
                      label: '右摇杆 (RS)',
                    ),
                  ],
                  onChanged: (val) => _updateBinding(
                    sel.id,
                    (b) => val == null
                        ? b.copyWith(clearGamepadStick: true)
                        : b.copyWith(gamepadStick: val),
                  ),
                ),
              ),
            ),

          // Kind-specific tuning controls
          if (sel.kind == KeymapBindingKind.repeatTap) ...[
            const SizedBox(height: 8),
            _inspectorRow(
              p,
              label: '连点间隔',
              child: Row(
                children: [
                  _Win11CompactSlider(
                    palette: p,
                    value: sel.intervalMs.toDouble(),
                    min: 40,
                    max: 500,
                    width: 122,
                    onChanged: (v) {
                      final ms = ((v / 10).round() * 10).clamp(40, 500);
                      _updateBinding(
                        sel.id,
                        (b) => b.copyWith(intervalMs: ms),
                        recordUndo: false,
                      );
                    },
                    onChangeStart: () => _pushUndo(),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${sel.intervalMs} ms',
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ),
            ),
          ],

          if (sel.kind == KeymapBindingKind.swipe) ...[
            const SizedBox(height: 8),
            _inspectorRow(
              p,
              label: '滑动时长',
              child: Row(
                children: [
                  _Win11CompactSlider(
                    palette: p,
                    value: sel.durationMs.toDouble(),
                    min: 60,
                    max: 600,
                    width: 122,
                    onChanged: (v) {
                      final ms = ((v / 10).round() * 10).clamp(60, 600);
                      _updateBinding(
                        sel.id,
                        (b) => b.copyWith(durationMs: ms),
                        recordUndo: false,
                      );
                    },
                    onChangeStart: () => _pushUndo(),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${sel.durationMs} ms',
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ),
            ),
          ],

          if (sel.kind == KeymapBindingKind.dpad) ...[
            const SizedBox(height: 8),
            _inspectorRow(
              p,
              label: '摇杆半径',
              child: Row(
                children: [
                  _Win11CompactSlider(
                    palette: p,
                    value: sel.radius,
                    min: 0.04,
                    max: 0.28,
                    width: 122,
                    onChanged: (v) {
                      _updateBinding(
                        sel.id,
                        (b) => b.copyWith(radius: v),
                        recordUndo: false,
                      );
                    },
                    onChangeStart: () => _pushUndo(),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${(sel.radius * 100).round()}%',
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ),
            ),
          ],

          if (sel.kind == KeymapBindingKind.keyRemap) ...[
            const SizedBox(height: 8),
            _inspectorRow(
              p,
              label: '安卓功能',
              child: Align(
                alignment: Alignment.centerLeft,
                child: Win11Dropdown<int>(
                  palette: p,
                  value: sel.linuxCode,
                  options: linuxOptions,
                  onChanged: (code) => _updateBinding(
                    sel.id,
                    (b) => b.copyWith(linuxCode: code),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dpadMiniKeyBtn(
    Win11Palette p,
    KeymapBindingModel dpad,
    String dirLabel,
    String? keyVal,
    _CaptureKind capKind,
  ) {
    final active =
        _captureTarget?.bindingId == dpad.id && _captureTarget?.kind == capKind;
    return Expanded(
      child: _ToolbarChipButton(
        palette: p,
        label: active ? '...' : '$dirLabel:${KeymapKeyHelper.displayLabel(keyVal)}',
        highlighted: active,
        expand: true,
        onTap: () {
          setState(() {
            _captureTarget =
                active ? null : _CaptureTarget(capKind, bindingId: dpad.id);
          });
          _editorFocusNode.requestFocus();
        },
      ),
    );
  }

  Widget _inspectorRow(
    Win11Palette p, {
    required String label,
    required Widget child,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 58,
          child: Text(
            label,
            style: TextStyle(fontSize: 11.5, color: p.textSecondary),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(child: child),
      ],
    );
  }

  Widget _buildNewProfileModal(Win11Palette p) {
    return Container(
      width: 360,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.dialogBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.outerBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x90000000),
            blurRadius: 32,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '新建键位方案',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '方案名称',
            style: TextStyle(fontSize: 12, color: p.textSecondary),
          ),
          const SizedBox(height: 6),
          Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: p.ctrlBg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: p.ctrlBorder),
            ),
            child: TextField(
              controller: _newNameController,
              focusNode: _newNameFocusNode,
              style: TextStyle(fontSize: 12.5, color: p.textPrimary),
              cursorColor: p.accent,
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: '例如：明日方舟-肉鸽、蔚蓝档案',
                hintStyle: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
              onSubmitted: (_) => _confirmCreateNewProfile(),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '初始模板',
            style: TextStyle(fontSize: 12, color: p.textSecondary),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _ToolbarChipButton(
                palette: p,
                label: '明日方舟默认',
                highlighted: _newTemplateIndex == 1,
                onTap: () => setState(() => _newTemplateIndex = 1),
              ),
              const SizedBox(width: 6),
              _ToolbarChipButton(
                palette: p,
                label: '空白方案',
                highlighted: _newTemplateIndex == 0,
                onTap: () => setState(() => _newTemplateIndex = 0),
              ),
              const SizedBox(width: 6),
              _ToolbarChipButton(
                palette: p,
                label: '复制当前',
                highlighted: _newTemplateIndex == 2,
                onTap: () => setState(() => _newTemplateIndex = 2),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Win11Button(
                palette: p,
                label: '取消',
                onTap: () {
                  setState(() => _showNewModal = false);
                  _editorFocusNode.requestFocus();
                },
              ),
              const SizedBox(width: 8),
              Win11Button(
                palette: p,
                label: '创建方案',
                accent: true,
                onTap: _confirmCreateNewProfile,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Shows a crisp small `×` delete button at the top-right corner when hovered or selected.
class _HoverableNodeShell extends StatefulWidget {
  const _HoverableNodeShell({
    required this.selected,
    required this.onDelete,
    required this.badgeWidth,
    required this.child,
    this.outerWidth = 96.0,
    this.showDelete = true,
  });

  final bool selected;
  final VoidCallback onDelete;
  final double badgeWidth;
  final double outerWidth;
  final Widget child;
  final bool showDelete;

  @override
  State<_HoverableNodeShell> createState() => _HoverableNodeShellState();
}

class _HoverableNodeShellState extends State<_HoverableNodeShell> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Stack(
        alignment: Alignment.topCenter,
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (widget.showDelete && (_hover || widget.selected))
            Positioned(
              top: 0,
              right: (widget.outerWidth - widget.badgeWidth) / 2 - 7,
              child: _MiniDeleteDot(onTap: widget.onDelete),
            ),
        ],
      ),
    );
  }
}

class _MiniDeleteDot extends StatefulWidget {
  const _MiniDeleteDot({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_MiniDeleteDot> createState() => _MiniDeleteDotState();
}

class _MiniDeleteDotState extends State<_MiniDeleteDot> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          width: 17,
          height: 17,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hover ? const Color(0xFFC42B1C) : const Color(0xE0262626),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xCCFFFFFF), width: 1),
          ),
          child: const Icon(
            Icons.close_rounded,
            size: 11,
            color: Color(0xFFFFFFFF),
          ),
        ),
      ),
    );
  }
}

/// Compact Win11 Fluent toolbar chip button.
class _ToolbarChipButton extends StatefulWidget {
  const _ToolbarChipButton({
    required this.palette,
    required this.label,
    required this.onTap,
    this.icon,
    this.highlighted = false,
    this.danger = false,
    this.enabled = true,
    this.expand = false,
  });

  final Win11Palette palette;
  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final bool highlighted;
  final bool danger;
  final bool enabled;
  final bool expand;

  @override
  State<_ToolbarChipButton> createState() => _ToolbarChipButtonState();
}

class _ToolbarChipButtonState extends State<_ToolbarChipButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    Color bg;
    Color fg;
    Color border;

    if (!widget.enabled) {
      bg = p.ctrlBg.withValues(alpha: 0.45);
      fg = p.textSecondary.withValues(alpha: 0.55);
      border = p.ctrlBorder;
    } else if (widget.highlighted) {
      bg = p.accent;
      fg = p.accentText;
      border = p.accent;
    } else if (widget.danger && _hover) {
      bg = p.danger;
      fg = const Color(0xFFFFFFFF);
      border = p.danger;
    } else {
      bg = _hover ? p.cardHover : p.ctrlBg;
      fg = widget.danger ? p.danger : p.textPrimary;
      border = p.ctrlBorder;
    }

    return MouseRegion(
      cursor: widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 13.5, color: fg),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight:
                        widget.highlighted ? FontWeight.w500 : FontWeight.w400,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Clean lightweight Win11 slider avoiding Material's default purple theme overlays.
class _Win11CompactSlider extends StatelessWidget {
  const _Win11CompactSlider({
    required this.palette,
    required this.value,
    required this.min,
    required this.max,
    required this.width,
    required this.onChanged,
    this.onChangeStart,
    this.enabled = true,
  });

  final Win11Palette palette;
  final double value;
  final double min;
  final double max;
  final double width;
  final ValueChanged<double> onChanged;
  final VoidCallback? onChangeStart;
  final bool enabled;

  void _emitFromLocalX(double localX) {
    if (!enabled) return;
    final t = ((localX - 6.0) / (width - 12.0)).clamp(0.0, 1.0);
    onChanged(min + t * (max - min));
  }

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final t = ((value - min) / (max - min)).clamp(0.0, 1.0);
    final usableW = width - 12.0;
    final thumbCenterX = 6.0 + t * usableW;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          if (!enabled) return;
          onChangeStart?.call();
          _emitFromLocalX(d.localPosition.dx);
        },
        onHorizontalDragStart: (d) {
          if (!enabled) return;
          onChangeStart?.call();
          _emitFromLocalX(d.localPosition.dx);
        },
        onHorizontalDragUpdate: (d) => _emitFromLocalX(d.localPosition.dx),
        child: SizedBox(
          width: width,
          height: 22,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              // Inactive track
              Positioned(
                left: 6,
                right: 6,
                child: Container(
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: p.toggleOff,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              // Active track
              Positioned(
                left: 6,
                width: t * usableW,
                child: Container(
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: p.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              // Thumb
              Positioned(
                left: thumbCenterX - 6,
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: p.accent,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: p.isDark
                          ? const Color(0xFF202020)
                          : const Color(0xFFFFFFFF),
                      width: 2,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GridCanvasPainter extends CustomPainter {
  const _GridCanvasPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()
      ..color = isDark ? const Color(0xFF141414) : const Color(0xFF232528);
    canvas.drawRect(Offset.zero & size, bg);

    final gridPaint = Paint()
      ..color = const Color(0x14FFFFFF)
      ..strokeWidth = 1.0;

    const cols = 16;
    const rows = 9;
    for (int i = 1; i < cols; i++) {
      final x = size.width * i / cols;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (int j = 1; j < rows; j++) {
      final y = size.height * j / rows;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final centerPaint = Paint()
      ..color = const Color(0x24FFFFFF)
      ..strokeWidth = 1.0;
    canvas.drawLine(
      Offset(size.width / 2, 0),
      Offset(size.width / 2, size.height),
      centerPaint,
    );
    canvas.drawLine(
      Offset(0, size.height / 2),
      Offset(size.width, size.height / 2),
      centerPaint,
    );
  }

  @override
  bool shouldRepaint(_GridCanvasPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

class _AlignmentGuidesPainter extends CustomPainter {
  const _AlignmentGuidesPainter({
    required this.guideX,
    required this.guideY,
    required this.accentColor,
  });

  final double? guideX;
  final double? guideY;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = accentColor.withValues(alpha: 0.72)
      ..strokeWidth = 1.0;

    if (guideX != null) {
      final x = guideX! * size.width;
      _drawDashedLine(canvas, Offset(x, 0), Offset(x, size.height), paint);
    }
    if (guideY != null) {
      final y = guideY! * size.height;
      _drawDashedLine(canvas, Offset(0, y), Offset(size.width, y), paint);
    }
  }

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    final total = (b - a).distance;
    if (total <= 0) return;
    final dir = (b - a) / total;
    const dash = 6.0;
    const gap = 4.0;
    double d = 0;
    while (d < total) {
      final end = math.min(d + dash, total);
      canvas.drawLine(a + dir * d, a + dir * end, paint);
      d += dash + gap;
    }
  }

  @override
  bool shouldRepaint(_AlignmentGuidesPainter oldDelegate) =>
      oldDelegate.guideX != guideX ||
      oldDelegate.guideY != guideY ||
      oldDelegate.accentColor != accentColor;
}

class _SwipeArrowsPainter extends CustomPainter {
  const _SwipeArrowsPainter({
    required this.swipes,
    required this.selectedId,
    required this.accentColor,
  });

  final List<KeymapBindingModel> swipes;
  final String? selectedId;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in swipes) {
      final p1 = Offset(s.x1 * size.width, s.y1 * size.height);
      final p2 = Offset(s.x2 * size.width, s.y2 * size.height);
      final diff = p2 - p1;
      final dist = diff.distance;
      if (dist < 4) continue;

      final selected = s.id == selectedId;
      final color = selected ? accentColor : const Color(0xCCFFFFFF);

      final linePaint = Paint()
        ..color = color
        ..strokeWidth = selected ? 2.6 : 2.0
        ..strokeCap = StrokeCap.round;

      final shadowPaint = Paint()
        ..color = const Color(0x88000000)
        ..strokeWidth = selected ? 4.6 : 4.0
        ..strokeCap = StrokeCap.round;

      final dir = diff / dist;
      final trimEnd = p2 - dir * math.min(18.0, dist * 0.35);

      canvas.drawLine(p1, trimEnd, shadowPaint);
      canvas.drawLine(p1, trimEnd, linePaint);

      // Crisp arrowhead right before end handle
      const headLen = 11.0;
      const headAngle = 0.45;
      final angle = math.atan2(diff.dy, diff.dx);
      final tip = trimEnd;
      final leftWing = Offset(
        tip.dx - headLen * math.cos(angle - headAngle),
        tip.dy - headLen * math.sin(angle - headAngle),
      );
      final rightWing = Offset(
        tip.dx - headLen * math.cos(angle + headAngle),
        tip.dy - headLen * math.sin(angle + headAngle),
      );

      final arrowPath = Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(leftWing.dx, leftWing.dy)
        ..lineTo(rightWing.dx, rightWing.dy)
        ..close();

      canvas.drawPath(arrowPath, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_SwipeArrowsPainter oldDelegate) {
    if (oldDelegate.selectedId != selectedId ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.swipes.length != swipes.length) {
      return true;
    }
    for (int i = 0; i < swipes.length; i++) {
      if (oldDelegate.swipes[i] != swipes[i]) return true;
    }
    return false;
  }
}
