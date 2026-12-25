import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Matches `GamepadStick` in `keymap_engine.rs` (`left_stick` / `right_stick`).
enum GamepadStick {
  leftStick('left_stick', '左摇杆 (LS)'),
  rightStick('right_stick', '右摇杆 (RS)');

  const GamepadStick(this.jsonValue, this.displayLabel);

  final String jsonValue;
  final String displayLabel;

  static GamepadStick? fromJson(Object? raw) {
    if (raw is! String) return null;
    switch (raw.trim().toLowerCase()) {
      case 'left_stick':
      case 'leftstick':
        return GamepadStick.leftStick;
      case 'right_stick':
      case 'rightstick':
        return GamepadStick.rightStick;
      default:
        return null;
    }
  }
}

/// Matches the 5 serde tagged variants of `KeymapBinding` in `keymap_engine.rs`.
enum KeymapBindingKind {
  tap('tap', '点击'),
  dpad('dpad', '摇杆'),
  swipe('swipe', '滑动'),
  repeatTap('repeat_tap', '连点'),
  keyRemap('key_remap', '系统键');

  const KeymapBindingKind(this.jsonValue, this.displayLabel);

  final String jsonValue;
  final String displayLabel;

  static KeymapBindingKind? fromJson(Object? raw) {
    if (raw is! String) return null;
    switch (raw.trim().toLowerCase()) {
      case 'tap':
        return KeymapBindingKind.tap;
      case 'dpad':
        return KeymapBindingKind.dpad;
      case 'swipe':
        return KeymapBindingKind.swipe;
      case 'repeat_tap':
        return KeymapBindingKind.repeatTap;
      case 'key_remap':
        return KeymapBindingKind.keyRemap;
      default:
        return null;
    }
  }
}

/// Common Android Linux evdev keycodes for `key_remap` bindings.
class AndroidLinuxKeyCode {
  const AndroidLinuxKeyCode({
    required this.code,
    required this.label,
    required this.defaultKey,
  });

  final int code;
  final String label;
  final String defaultKey;

  static const int back = 158; // KEY_BACK
  static const int home = 172; // KEY_HOMEPAGE
  static const int menu = 139; // KEY_MENU
  static const int volumeUp = 115; // KEY_VOLUMEUP
  static const int volumeDown = 114; // KEY_VOLUMEDOWN

  static const List<AndroidLinuxKeyCode> presets = [
    AndroidLinuxKeyCode(code: back, label: '返回 (Back · 158)', defaultKey: 'Esc'),
    AndroidLinuxKeyCode(code: home, label: '主页 (Home · 172)', defaultKey: 'F2'),
    AndroidLinuxKeyCode(code: menu, label: '菜单 (Menu · 139)', defaultKey: 'F3'),
    AndroidLinuxKeyCode(code: volumeUp, label: '音量 + (115)', defaultKey: 'Equal'),
    AndroidLinuxKeyCode(code: volumeDown, label: '音量 - (114)', defaultKey: 'Minus'),
  ];

  static String labelForCode(int code) {
    for (final p in presets) {
      if (p.code == code) return p.label;
    }
    return '自定义键码 ($code)';
  }
}

/// Friendly gamepad button option aligned with `parse_gamepad_button` in `keymap_engine.rs`.
class GamepadButtonOption {
  const GamepadButtonOption({
    required this.value,
    required this.label,
    required this.shortLabel,
  });

  final String? value;
  final String label;
  final String shortLabel;

  static const List<GamepadButtonOption> all = [
    GamepadButtonOption(value: null, label: '未绑定', shortLabel: ''),
    GamepadButtonOption(value: 'A', label: 'A 键', shortLabel: 'A'),
    GamepadButtonOption(value: 'B', label: 'B 键', shortLabel: 'B'),
    GamepadButtonOption(value: 'X', label: 'X 键', shortLabel: 'X'),
    GamepadButtonOption(value: 'Y', label: 'Y 键', shortLabel: 'Y'),
    GamepadButtonOption(value: 'LB', label: 'LB (左肩键)', shortLabel: 'LB'),
    GamepadButtonOption(value: 'RB', label: 'RB (右肩键)', shortLabel: 'RB'),
    GamepadButtonOption(value: 'LT', label: 'LT (左扳机)', shortLabel: 'LT'),
    GamepadButtonOption(value: 'RT', label: 'RT (右扳机)', shortLabel: 'RT'),
    GamepadButtonOption(value: 'Start', label: 'Start (菜单)', shortLabel: 'Start'),
    GamepadButtonOption(value: 'Back', label: 'Back (视图)', shortLabel: 'Back'),
    GamepadButtonOption(value: 'LS', label: 'LS (左摇杆按下)', shortLabel: 'LS'),
    GamepadButtonOption(value: 'RS', label: 'RS (右摇杆按下)', shortLabel: 'RS'),
    GamepadButtonOption(value: 'DPadUp', label: '十字键 ↑', shortLabel: 'D↑'),
    GamepadButtonOption(value: 'DPadDown', label: '十字键 ↓', shortLabel: 'D↓'),
    GamepadButtonOption(value: 'DPadLeft', label: '十字键 ←', shortLabel: 'D←'),
    GamepadButtonOption(value: 'DPadRight', label: '十字键 →', shortLabel: 'D→'),
  ];

  static String? normalize(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    switch (raw.trim().toUpperCase()) {
      case 'A':
        return 'A';
      case 'B':
        return 'B';
      case 'X':
        return 'X';
      case 'Y':
        return 'Y';
      case 'LB':
        return 'LB';
      case 'RB':
        return 'RB';
      case 'BACK':
      case 'VIEW':
      case 'SELECT':
        return 'Back';
      case 'START':
      case 'MENU':
        return 'Start';
      case 'LS':
      case 'L3':
        return 'LS';
      case 'RS':
      case 'R3':
        return 'RS';
      case 'DPADUP':
      case 'DPAD_UP':
        return 'DPadUp';
      case 'DPADDOWN':
      case 'DPAD_DOWN':
        return 'DPadDown';
      case 'DPADLEFT':
      case 'DPAD_LEFT':
        return 'DPadLeft';
      case 'DPADRIGHT':
      case 'DPAD_RIGHT':
        return 'DPadRight';
      case 'LT':
        return 'LT';
      case 'RT':
        return 'RT';
      default:
        return raw.trim();
    }
  }

  static String shortLabelFor(String? raw) {
    final norm = normalize(raw);
    if (norm == null) return '';
    for (final opt in all) {
      if (opt.value == norm) return opt.shortLabel;
    }
    return norm;
  }
}

/// Bidirectional mapping between Flutter `LogicalKeyboardKey`, `keymap_engine.rs`
/// `parse_vk_name` strings, and friendly Chinese keycap labels.
class KeymapKeyHelper {
  const KeymapKeyHelper._();

  static final Map<LogicalKeyboardKey, String> _logicalToVkName = {
    // Letters A-Z
    LogicalKeyboardKey.keyA: 'A',
    LogicalKeyboardKey.keyB: 'B',
    LogicalKeyboardKey.keyC: 'C',
    LogicalKeyboardKey.keyD: 'D',
    LogicalKeyboardKey.keyE: 'E',
    LogicalKeyboardKey.keyF: 'F',
    LogicalKeyboardKey.keyG: 'G',
    LogicalKeyboardKey.keyH: 'H',
    LogicalKeyboardKey.keyI: 'I',
    LogicalKeyboardKey.keyJ: 'J',
    LogicalKeyboardKey.keyK: 'K',
    LogicalKeyboardKey.keyL: 'L',
    LogicalKeyboardKey.keyM: 'M',
    LogicalKeyboardKey.keyN: 'N',
    LogicalKeyboardKey.keyO: 'O',
    LogicalKeyboardKey.keyP: 'P',
    LogicalKeyboardKey.keyQ: 'Q',
    LogicalKeyboardKey.keyR: 'R',
    LogicalKeyboardKey.keyS: 'S',
    LogicalKeyboardKey.keyT: 'T',
    LogicalKeyboardKey.keyU: 'U',
    LogicalKeyboardKey.keyV: 'V',
    LogicalKeyboardKey.keyW: 'W',
    LogicalKeyboardKey.keyX: 'X',
    LogicalKeyboardKey.keyY: 'Y',
    LogicalKeyboardKey.keyZ: 'Z',
    // Digits 0-9
    LogicalKeyboardKey.digit0: '0',
    LogicalKeyboardKey.digit1: '1',
    LogicalKeyboardKey.digit2: '2',
    LogicalKeyboardKey.digit3: '3',
    LogicalKeyboardKey.digit4: '4',
    LogicalKeyboardKey.digit5: '5',
    LogicalKeyboardKey.digit6: '6',
    LogicalKeyboardKey.digit7: '7',
    LogicalKeyboardKey.digit8: '8',
    LogicalKeyboardKey.digit9: '9',
    // Numpad digits (Windows VK_NUMPAD0..9 via hex supported by parse_vk_name)
    LogicalKeyboardKey.numpad0: '0x60',
    LogicalKeyboardKey.numpad1: '0x61',
    LogicalKeyboardKey.numpad2: '0x62',
    LogicalKeyboardKey.numpad3: '0x63',
    LogicalKeyboardKey.numpad4: '0x64',
    LogicalKeyboardKey.numpad5: '0x65',
    LogicalKeyboardKey.numpad6: '0x66',
    LogicalKeyboardKey.numpad7: '0x67',
    LogicalKeyboardKey.numpad8: '0x68',
    LogicalKeyboardKey.numpad9: '0x69',
    // Function keys F1-F12
    LogicalKeyboardKey.f1: 'F1',
    LogicalKeyboardKey.f2: 'F2',
    LogicalKeyboardKey.f3: 'F3',
    LogicalKeyboardKey.f4: 'F4',
    LogicalKeyboardKey.f5: 'F5',
    LogicalKeyboardKey.f6: 'F6',
    LogicalKeyboardKey.f7: 'F7',
    LogicalKeyboardKey.f8: 'F8',
    LogicalKeyboardKey.f9: 'F9',
    LogicalKeyboardKey.f10: 'F10',
    LogicalKeyboardKey.f11: 'F11',
    LogicalKeyboardKey.f12: 'F12',
    // Common control / navigation keys
    LogicalKeyboardKey.space: 'Space',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.enter: 'Enter',
    LogicalKeyboardKey.numpadEnter: 'Enter',
    LogicalKeyboardKey.escape: 'Esc',
    LogicalKeyboardKey.backspace: 'Backspace',
    LogicalKeyboardKey.arrowLeft: 'Left',
    LogicalKeyboardKey.arrowUp: 'Up',
    LogicalKeyboardKey.arrowRight: 'Right',
    LogicalKeyboardKey.arrowDown: 'Down',
    // Modifiers: use generic Shift/Ctrl/Alt because WM_KEYDOWN wParam sends VK_SHIFT/CONTROL/MENU
    LogicalKeyboardKey.shift: 'Shift',
    LogicalKeyboardKey.shiftLeft: 'Shift',
    LogicalKeyboardKey.shiftRight: 'Shift',
    LogicalKeyboardKey.control: 'Ctrl',
    LogicalKeyboardKey.controlLeft: 'Ctrl',
    LogicalKeyboardKey.controlRight: 'Ctrl',
    LogicalKeyboardKey.alt: 'Alt',
    LogicalKeyboardKey.altLeft: 'Alt',
    LogicalKeyboardKey.altRight: 'Alt',
    // Punctuation matching parse_vk_name
    LogicalKeyboardKey.minus: 'Minus',
    LogicalKeyboardKey.equal: 'Equal',
    LogicalKeyboardKey.bracketLeft: 'LBracket',
    LogicalKeyboardKey.bracketRight: 'RBracket',
    LogicalKeyboardKey.backquote: 'Grave',
    LogicalKeyboardKey.comma: 'Comma',
    LogicalKeyboardKey.period: 'Period',
    LogicalKeyboardKey.slash: 'Slash',
    LogicalKeyboardKey.semicolon: 'Semicolon',
    LogicalKeyboardKey.quoteSingle: 'Quote',
  };

  static final Map<String, LogicalKeyboardKey> _vkNameToLogical = {
    for (final entry in _logicalToVkName.entries)
      entry.value.toUpperCase(): entry.key,
    'RETURN': LogicalKeyboardKey.enter,
    'ESCAPE': LogicalKeyboardKey.escape,
    'BS': LogicalKeyboardKey.backspace,
    'CONTROL': LogicalKeyboardKey.control,
    'LSHIFT': LogicalKeyboardKey.shiftLeft,
    'RSHIFT': LogicalKeyboardKey.shiftRight,
    'LCTRL': LogicalKeyboardKey.controlLeft,
    'RCTRL': LogicalKeyboardKey.controlRight,
    'LALT': LogicalKeyboardKey.altLeft,
    'RALT': LogicalKeyboardKey.altRight,
    'TILDE': LogicalKeyboardKey.backquote,
  };

  /// Converts a Flutter [LogicalKeyboardKey] into a `keymap_engine.rs` `parse_vk_name` string.
  static String? fromLogicalKey(LogicalKeyboardKey key) {
    final direct = _logicalToVkName[key];
    if (direct != null) return direct;

    // Fallback for shifted ASCII characters (e.g., Shift+1 -> '!' or uppercase letter).
    final label = key.keyLabel.trim();
    if (label.length == 1) {
      final upper = label.toUpperCase();
      final code = upper.codeUnitAt(0);
      if ((code >= 0x41 && code <= 0x5A) || (code >= 0x30 && code <= 0x39)) {
        return upper;
      }
      switch (label) {
        case '-':
        case '_':
          return 'Minus';
        case '=':
        case '+':
          return 'Equal';
        case '[':
        case '{':
          return 'LBracket';
        case ']':
        case '}':
          return 'RBracket';
        case '`':
        case '~':
          return 'Grave';
        case ',':
        case '<':
          return 'Comma';
        case '.':
        case '>':
          return 'Period';
        case '/':
        case '?':
          return 'Slash';
        case ';':
        case ':':
          return 'Semicolon';
        case "'":
        case '"':
          return 'Quote';
      }
    }
    return null;
  }

  /// Reverse lookup: `parse_vk_name` string -> Flutter [LogicalKeyboardKey].
  static LogicalKeyboardKey? toLogicalKey(String? vkName) {
    if (vkName == null || vkName.trim().isEmpty) return null;
    return _vkNameToLogical[vkName.trim().toUpperCase()];
  }

  /// Friendly Chinese/compact display name for keycaps and HUD badges.
  static String displayLabel(String? vkName) {
    if (vkName == null || vkName.trim().isEmpty) return '未设';
    final raw = vkName.trim();
    final upper = raw.toUpperCase();
    if (upper.length == 1) return upper;

    switch (upper) {
      case 'SPACE':
        return '空格';
      case 'TAB':
        return 'Tab';
      case 'ENTER':
      case 'RETURN':
        return '回车';
      case 'ESC':
      case 'ESCAPE':
        return 'Esc';
      case 'BACKSPACE':
      case 'BS':
        return '退格';
      case 'UP':
        return '↑';
      case 'DOWN':
        return '↓';
      case 'LEFT':
        return '←';
      case 'RIGHT':
        return '→';
      case 'SHIFT':
        return 'Shift';
      case 'LSHIFT':
        return '左Shift';
      case 'RSHIFT':
        return '右Shift';
      case 'CTRL':
      case 'CONTROL':
        return 'Ctrl';
      case 'LCTRL':
        return '左Ctrl';
      case 'RCTRL':
        return '右Ctrl';
      case 'ALT':
        return 'Alt';
      case 'LALT':
        return '左Alt';
      case 'RALT':
        return '右Alt';
      case 'MINUS':
        return '-';
      case 'EQUAL':
        return '=';
      case 'LBRACKET':
        return '[';
      case 'RBRACKET':
        return ']';
      case 'GRAVE':
      case 'TILDE':
        return '`';
      case 'COMMA':
        return ',';
      case 'PERIOD':
        return '.';
      case 'SLASH':
        return '/';
      case 'SEMICOLON':
        return ';';
      case 'QUOTE':
        return "'";
      case '0X60':
        return 'Num0';
      case '0X61':
        return 'Num1';
      case '0X62':
        return 'Num2';
      case '0X63':
        return 'Num3';
      case '0X64':
        return 'Num4';
      case '0X65':
        return 'Num5';
      case '0X66':
        return 'Num6';
      case '0X67':
        return 'Num7';
      case '0X68':
        return 'Num8';
      case '0X69':
        return 'Num9';
      default:
        if (upper.startsWith('F') && upper.length <= 3) {
          return upper;
        }
        return raw;
    }
  }

  /// Normalizes a key string for case-insensitive duplicate checking.
  static String? canonicalKey(String? vkName) {
    if (vkName == null || vkName.trim().isEmpty) return null;
    final upper = vkName.trim().toUpperCase();
    switch (upper) {
      case 'RETURN':
        return 'ENTER';
      case 'ESCAPE':
        return 'ESC';
      case 'BS':
        return 'BACKSPACE';
      case 'CONTROL':
        return 'CTRL';
      case 'TILDE':
        return 'GRAVE';
      default:
        return upper;
    }
  }
}

double _roundCoord(double v) => (v * 10000.0).round() / 10000.0;

/// Single keymap binding matching `KeymapBinding` in `keymap_engine.rs` 1:1.
class KeymapBindingModel {
  const KeymapBindingModel({
    required this.kind,
    required this.id,
    this.label,
    this.key,
    this.gamepad,
    this.x = 0.5,
    this.y = 0.5,
    this.up,
    this.down,
    this.left,
    this.right,
    this.gamepadStick,
    this.radius = 0.10,
    this.x1 = 0.40,
    this.y1 = 0.50,
    this.x2 = 0.60,
    this.y2 = 0.50,
    this.durationMs = 180,
    this.steps = 8,
    this.intervalMs = 100,
    this.linuxCode = AndroidLinuxKeyCode.back,
  });

  factory KeymapBindingModel.tap({
    required String id,
    String? label,
    String? key,
    String? gamepad,
    required double x,
    required double y,
  }) {
    return KeymapBindingModel(
      kind: KeymapBindingKind.tap,
      id: id,
      label: label,
      key: key,
      gamepad: gamepad,
      x: x,
      y: y,
    );
  }

  factory KeymapBindingModel.dpad({
    required String id,
    String? label,
    String? up = 'W',
    String? down = 'S',
    String? left = 'A',
    String? right = 'D',
    GamepadStick? gamepadStick = GamepadStick.leftStick,
    double x = 0.18,
    double y = 0.72,
    double radius = 0.11,
  }) {
    return KeymapBindingModel(
      kind: KeymapBindingKind.dpad,
      id: id,
      label: label,
      up: up,
      down: down,
      left: left,
      right: right,
      gamepadStick: gamepadStick,
      x: x,
      y: y,
      radius: radius,
    );
  }

  factory KeymapBindingModel.swipe({
    required String id,
    String? label,
    String? key,
    String? gamepad,
    double x1 = 0.42,
    double y1 = 0.52,
    double x2 = 0.58,
    double y2 = 0.52,
    int durationMs = 180,
    int steps = 8,
  }) {
    return KeymapBindingModel(
      kind: KeymapBindingKind.swipe,
      id: id,
      label: label,
      key: key,
      gamepad: gamepad,
      x1: x1,
      y1: y1,
      x2: x2,
      y2: y2,
      durationMs: durationMs,
      steps: steps,
    );
  }

  factory KeymapBindingModel.repeatTap({
    required String id,
    String? label,
    String? key,
    String? gamepad,
    required double x,
    required double y,
    int intervalMs = 100,
  }) {
    return KeymapBindingModel(
      kind: KeymapBindingKind.repeatTap,
      id: id,
      label: label,
      key: key,
      gamepad: gamepad,
      x: x,
      y: y,
      intervalMs: intervalMs,
    );
  }

  factory KeymapBindingModel.keyRemap({
    required String id,
    String? label,
    String? key,
    String? gamepad,
    int linuxCode = AndroidLinuxKeyCode.back,
  }) {
    return KeymapBindingModel(
      kind: KeymapBindingKind.keyRemap,
      id: id,
      label: label,
      key: key,
      gamepad: gamepad,
      linuxCode: linuxCode,
    );
  }

  final KeymapBindingKind kind;
  final String id;
  final String? label;

  // Tap, Swipe, RepeatTap, KeyRemap
  final String? key;
  final String? gamepad;

  // Tap, Dpad, RepeatTap
  final double x;
  final double y;

  // Dpad
  final String? up;
  final String? down;
  final String? left;
  final String? right;
  final GamepadStick? gamepadStick;
  final double radius;

  // Swipe
  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final int durationMs;
  final int steps;

  // RepeatTap
  final int intervalMs;

  // KeyRemap
  final int linuxCode;

  /// Friendly keycap string for UI & HUD display.
  String get primaryKeyLabel {
    if (kind == KeymapBindingKind.dpad) {
      final parts = [up, left, down, right]
          .where((k) => k != null && k.trim().isNotEmpty)
          .map(KeymapKeyHelper.displayLabel)
          .join();
      if (parts.isNotEmpty) return parts;
      if (gamepadStick != null) {
        return gamepadStick == GamepadStick.leftStick ? 'LS' : 'RS';
      }
      return '摇杆';
    }
    if (key != null && key!.trim().isNotEmpty) {
      return KeymapKeyHelper.displayLabel(key);
    }
    if (gamepad != null && gamepad!.trim().isNotEmpty) {
      return GamepadButtonOption.shortLabelFor(gamepad);
    }
    return '未设';
  }

  /// Display title shown in tooltips, HUD captions, and duplicate warnings.
  String get displayCaption {
    if (label != null && label!.trim().isNotEmpty) return label!.trim();
    return kind.displayLabel;
  }

  /// All keyboard key strings currently assigned to this binding.
  List<String> get assignedKeys {
    if (kind == KeymapBindingKind.dpad) {
      return [up, down, left, right]
          .whereType<String>()
          .where((k) => k.trim().isNotEmpty)
          .toList();
    }
    if (key != null && key!.trim().isNotEmpty) return [key!];
    return const [];
  }

  KeymapBindingModel copyWith({
    KeymapBindingKind? kind,
    String? id,
    String? label,
    bool clearLabel = false,
    String? key,
    bool clearKey = false,
    String? gamepad,
    bool clearGamepad = false,
    double? x,
    double? y,
    String? up,
    bool clearUp = false,
    String? down,
    bool clearDown = false,
    String? left,
    bool clearLeft = false,
    String? right,
    bool clearRight = false,
    GamepadStick? gamepadStick,
    bool clearGamepadStick = false,
    double? radius,
    double? x1,
    double? y1,
    double? x2,
    double? y2,
    int? durationMs,
    int? steps,
    int? intervalMs,
    int? linuxCode,
  }) {
    return KeymapBindingModel(
      kind: kind ?? this.kind,
      id: id ?? this.id,
      label: clearLabel ? null : (label ?? this.label),
      key: clearKey ? null : (key ?? this.key),
      gamepad: clearGamepad ? null : (gamepad ?? this.gamepad),
      x: x ?? this.x,
      y: y ?? this.y,
      up: clearUp ? null : (up ?? this.up),
      down: clearDown ? null : (down ?? this.down),
      left: clearLeft ? null : (left ?? this.left),
      right: clearRight ? null : (right ?? this.right),
      gamepadStick:
          clearGamepadStick ? null : (gamepadStick ?? this.gamepadStick),
      radius: radius ?? this.radius,
      x1: x1 ?? this.x1,
      y1: y1 ?? this.y1,
      x2: x2 ?? this.x2,
      y2: y2 ?? this.y2,
      durationMs: durationMs ?? this.durationMs,
      steps: steps ?? this.steps,
      intervalMs: intervalMs ?? this.intervalMs,
      linuxCode: linuxCode ?? this.linuxCode,
    );
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      'kind': kind.jsonValue,
      'id': id,
    };
    if (label != null && label!.trim().isNotEmpty) {
      map['label'] = label!.trim();
    }

    switch (kind) {
      case KeymapBindingKind.tap:
        if (key != null && key!.trim().isNotEmpty) map['key'] = key!.trim();
        if (gamepad != null && gamepad!.trim().isNotEmpty) {
          map['gamepad'] = gamepad!.trim();
        }
        map['x'] = _roundCoord(x.clamp(0.0, 1.0));
        map['y'] = _roundCoord(y.clamp(0.0, 1.0));
        break;
      case KeymapBindingKind.dpad:
        if (up != null && up!.trim().isNotEmpty) map['up'] = up!.trim();
        if (down != null && down!.trim().isNotEmpty) map['down'] = down!.trim();
        if (left != null && left!.trim().isNotEmpty) map['left'] = left!.trim();
        if (right != null && right!.trim().isNotEmpty) {
          map['right'] = right!.trim();
        }
        if (gamepadStick != null) {
          map['gamepad_stick'] = gamepadStick!.jsonValue;
        }
        map['x'] = _roundCoord(x.clamp(0.0, 1.0));
        map['y'] = _roundCoord(y.clamp(0.0, 1.0));
        map['radius'] = _roundCoord(radius.clamp(0.02, 0.45));
        break;
      case KeymapBindingKind.swipe:
        if (key != null && key!.trim().isNotEmpty) map['key'] = key!.trim();
        if (gamepad != null && gamepad!.trim().isNotEmpty) {
          map['gamepad'] = gamepad!.trim();
        }
        map['x1'] = _roundCoord(x1.clamp(0.0, 1.0));
        map['y1'] = _roundCoord(y1.clamp(0.0, 1.0));
        map['x2'] = _roundCoord(x2.clamp(0.0, 1.0));
        map['y2'] = _roundCoord(y2.clamp(0.0, 1.0));
        map['duration_ms'] = durationMs.clamp(16, 2000);
        map['steps'] = steps.clamp(1, 40);
        break;
      case KeymapBindingKind.repeatTap:
        if (key != null && key!.trim().isNotEmpty) map['key'] = key!.trim();
        if (gamepad != null && gamepad!.trim().isNotEmpty) {
          map['gamepad'] = gamepad!.trim();
        }
        map['x'] = _roundCoord(x.clamp(0.0, 1.0));
        map['y'] = _roundCoord(y.clamp(0.0, 1.0));
        map['interval_ms'] = intervalMs.clamp(40, 2000);
        break;
      case KeymapBindingKind.keyRemap:
        if (key != null && key!.trim().isNotEmpty) map['key'] = key!.trim();
        if (gamepad != null && gamepad!.trim().isNotEmpty) {
          map['gamepad'] = gamepad!.trim();
        }
        map['linux_code'] = linuxCode.clamp(1, 65535);
        break;
    }
    return map;
  }

  static KeymapBindingModel? fromJson(Map<String, dynamic> json) {
    final kind = KeymapBindingKind.fromJson(json['kind']);
    if (kind == null) return null;
    final id = (json['id'] as String?)?.trim();
    if (id == null || id.isEmpty) return null;

    String? optStr(String field) {
      final v = json[field];
      if (v is String && v.trim().isNotEmpty) return v.trim();
      return null;
    }

    double optDouble(String field, double fallback) {
      final v = json[field];
      if (v is num && v.isFinite) return v.toDouble();
      return fallback;
    }

    int optInt(String field, int fallback) {
      final v = json[field];
      if (v is num && v.isFinite) return v.toInt();
      return fallback;
    }

    switch (kind) {
      case KeymapBindingKind.tap:
        return KeymapBindingModel.tap(
          id: id,
          label: optStr('label'),
          key: optStr('key'),
          gamepad: GamepadButtonOption.normalize(optStr('gamepad')),
          x: optDouble('x', 0.5).clamp(0.0, 1.0),
          y: optDouble('y', 0.5).clamp(0.0, 1.0),
        );
      case KeymapBindingKind.dpad:
        return KeymapBindingModel.dpad(
          id: id,
          label: optStr('label'),
          up: optStr('up'),
          down: optStr('down'),
          left: optStr('left'),
          right: optStr('right'),
          gamepadStick: GamepadStick.fromJson(json['gamepad_stick']),
          x: optDouble('x', 0.18).clamp(0.0, 1.0),
          y: optDouble('y', 0.72).clamp(0.0, 1.0),
          radius: optDouble('radius', 0.11).clamp(0.02, 0.45),
        );
      case KeymapBindingKind.swipe:
        return KeymapBindingModel.swipe(
          id: id,
          label: optStr('label'),
          key: optStr('key'),
          gamepad: GamepadButtonOption.normalize(optStr('gamepad')),
          x1: optDouble('x1', 0.42).clamp(0.0, 1.0),
          y1: optDouble('y1', 0.52).clamp(0.0, 1.0),
          x2: optDouble('x2', 0.58).clamp(0.0, 1.0),
          y2: optDouble('y2', 0.52).clamp(0.0, 1.0),
          durationMs: optInt('duration_ms', 180).clamp(16, 2000),
          steps: optInt('steps', 8).clamp(1, 40),
        );
      case KeymapBindingKind.repeatTap:
        return KeymapBindingModel.repeatTap(
          id: id,
          label: optStr('label'),
          key: optStr('key'),
          gamepad: GamepadButtonOption.normalize(optStr('gamepad')),
          x: optDouble('x', 0.5).clamp(0.0, 1.0),
          y: optDouble('y', 0.5).clamp(0.0, 1.0),
          intervalMs: optInt('interval_ms', 100).clamp(40, 2000),
        );
      case KeymapBindingKind.keyRemap:
        return KeymapBindingModel.keyRemap(
          id: id,
          label: optStr('label'),
          key: optStr('key'),
          gamepad: GamepadButtonOption.normalize(optStr('gamepad')),
          linuxCode: optInt('linux_code', AndroidLinuxKeyCode.back).clamp(1, 65535),
        );
    }
  }

  /// Converts a visual binding into a HUD overlay payload map for `LaeHudOverlay`.
  /// Returns `null` for `key_remap` bindings which have no screen coordinates.
  Map<String, dynamic>? toHudItem() {
    switch (kind) {
      case KeymapBindingKind.tap:
      case KeymapBindingKind.repeatTap:
        return {
          'kind': kind.jsonValue,
          'keyLabel': primaryKeyLabel,
          'caption': label?.trim() ?? '',
          'x': x,
          'y': y,
          'x2': x,
          'y2': y,
          'radius': 0.0,
        };
      case KeymapBindingKind.dpad:
        return {
          'kind': kind.jsonValue,
          'keyLabel': primaryKeyLabel,
          'caption': label?.trim() ?? '',
          'x': x,
          'y': y,
          'x2': x,
          'y2': y,
          'radius': radius,
        };
      case KeymapBindingKind.swipe:
        return {
          'kind': kind.jsonValue,
          'keyLabel': primaryKeyLabel,
          'caption': label?.trim() ?? '',
          'x': x1,
          'y': y1,
          'x2': x2,
          'y2': y2,
          'radius': 0.0,
        };
      case KeymapBindingKind.keyRemap:
        return null;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is KeymapBindingModel &&
        other.kind == kind &&
        other.id == id &&
        other.label == label &&
        other.key == key &&
        other.gamepad == gamepad &&
        other.x == x &&
        other.y == y &&
        other.up == up &&
        other.down == down &&
        other.left == left &&
        other.right == right &&
        other.gamepadStick == gamepadStick &&
        other.radius == radius &&
        other.x1 == x1 &&
        other.y1 == y1 &&
        other.x2 == x2 &&
        other.y2 == y2 &&
        other.durationMs == durationMs &&
        other.steps == steps &&
        other.intervalMs == intervalMs &&
        other.linuxCode == linuxCode;
  }

  @override
  int get hashCode => Object.hashAll([
        kind,
        id,
        label,
        key,
        gamepad,
        x,
        y,
        up,
        down,
        left,
        right,
        gamepadStick,
        radius,
        x1,
        y1,
        x2,
        y2,
        durationMs,
        steps,
        intervalMs,
        linuxCode,
      ]);
}

/// Entry describing a `.json` profile file discovered under `<repoRoot>\profiles\`.
class KeymapProfileFileEntry {
  const KeymapProfileFileEntry({
    required this.path,
    required this.fileName,
    required this.displayName,
  });

  final String path;
  final String fileName;
  final String displayName;
}

/// Full keymap profile matching `KeymapProfile` in `keymap_engine.rs` 1:1.
class KeymapProfileModel {
  const KeymapProfileModel({
    this.version = 1,
    required this.name,
    this.enabled = true,
    this.toggleKey = 'F1',
    this.bindings = const [],
  });

  final int version;
  final String name;
  final bool enabled;
  final String? toggleKey;
  final List<KeymapBindingModel> bindings;

  /// Matches `profiles/arknights.json` coordinates & bindings with friendly Chinese labels.
  factory KeymapProfileModel.arknightsDefault() {
    return KeymapProfileModel(
      version: 1,
      name: '明日方舟默认 (16:9)',
      enabled: true,
      toggleKey: 'F1',
      bindings: [
        KeymapBindingModel.tap(
          id: 'pause',
          label: '暂停',
          key: 'Space',
          gamepad: 'Start',
          x: 0.945,
          y: 0.068,
        ),
        KeymapBindingModel.tap(
          id: 'speed_2x',
          label: '2倍速',
          key: 'Tab',
          gamepad: 'Back',
          x: 0.878,
          y: 0.068,
        ),
        KeymapBindingModel.tap(
          id: 'skill',
          label: '技能',
          key: 'E',
          gamepad: 'X',
          x: 0.725,
          y: 0.655,
        ),
        KeymapBindingModel.tap(
          id: 'retreat',
          label: '撤退',
          key: 'Q',
          gamepad: 'Y',
          x: 0.315,
          y: 0.425,
        ),
        KeymapBindingModel.keyRemap(
          id: 'android_back',
          label: '返回',
          key: 'Esc',
          gamepad: 'B',
          linuxCode: AndroidLinuxKeyCode.back,
        ),
      ],
    );
  }

  /// Creates an empty profile with a clean default `F1` toggle key.
  factory KeymapProfileModel.empty(String name) {
    final trimmed = name.trim();
    return KeymapProfileModel(
      version: 1,
      name: trimmed.isEmpty ? '自定义方案' : trimmed,
      enabled: true,
      toggleKey: 'F1',
      bindings: const [],
    );
  }

  KeymapProfileModel copyWith({
    int? version,
    String? name,
    bool? enabled,
    String? toggleKey,
    bool clearToggleKey = false,
    List<KeymapBindingModel>? bindings,
  }) {
    return KeymapProfileModel(
      version: version ?? this.version,
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
      toggleKey: clearToggleKey ? null : (toggleKey ?? this.toggleKey),
      bindings: bindings ?? List<KeymapBindingModel>.from(this.bindings),
    );
  }

  KeymapProfileModel deepCopy() => copyWith(
        bindings: List<KeymapBindingModel>.from(bindings),
      );

  /// Generates a unique binding id with the given prefix.
  String generateUniqueId(String prefix) {
    final existing = bindings.map((b) => b.id).toSet();
    for (int i = 1; i < 10000; i++) {
      final candidate = '${prefix}_$i';
      if (!existing.contains(candidate)) return candidate;
    }
    return '${prefix}_${DateTime.now().millisecondsSinceEpoch}';
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      'version': version,
      'name': name,
      'enabled': enabled,
    };
    if (toggleKey != null && toggleKey!.trim().isNotEmpty) {
      map['toggle_key'] = toggleKey!.trim();
    }
    map['bindings'] = bindings.map((b) => b.toJson()).toList();
    return map;
  }

  String toPrettyJson() {
    const encoder = JsonEncoder.withIndent('  ');
    return '${encoder.convert(toJson())}\n';
  }

  /// Builds the `items` list payload for `LaeBridge.updateHudOverlay`.
  /// Each item map has keys: `kind`, `keyLabel`, `caption`, `x`, `y`, `x2`, `y2`, `radius`.
  List<Map<String, dynamic>> toHudItems() {
    final result = <Map<String, dynamic>>[];
    for (final b in bindings) {
      final item = b.toHudItem();
      if (item != null) {
        result.add(item);
      }
    }
    return result;
  }

  factory KeymapProfileModel.fromJson(Map<String, dynamic> json) {
    final rawBindings = json['bindings'];
    final parsedBindings = <KeymapBindingModel>[];
    if (rawBindings is List) {
      for (final entry in rawBindings) {
        if (entry is Map<String, dynamic>) {
          final parsed = KeymapBindingModel.fromJson(entry);
          if (parsed != null) parsedBindings.add(parsed);
        } else if (entry is Map) {
          final parsed = KeymapBindingModel.fromJson(
            Map<String, dynamic>.from(entry),
          );
          if (parsed != null) parsedBindings.add(parsed);
        }
      }
    }
    final rawToggle = json['toggle_key'];
    return KeymapProfileModel(
      version: (json['version'] as num?)?.toInt() ?? 1,
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : '未命名方案',
      enabled: (json['enabled'] as bool?) ?? true,
      toggleKey: (rawToggle is String && rawToggle.trim().isNotEmpty)
          ? rawToggle.trim()
          : null,
      bindings: parsedBindings,
    );
  }

  // ---- File helpers ----

  static String profilesDir(String repoRoot) {
    final clean = repoRoot.replaceAll(RegExp(r'[\\/]+$'), '');
    return '$clean\\profiles';
  }

  static String defaultArknightsPath(String repoRoot) {
    return '${profilesDir(repoRoot)}\\arknights.json';
  }

  /// Resolves a relative path (like `profiles\arknights.json`) against [repoRoot].
  static String resolvePath(String repoRoot, String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return defaultArknightsPath(repoRoot);
    final isAbs = trimmed.startsWith(r'\\') ||
        trimmed.startsWith('/') ||
        (trimmed.length >= 2 && trimmed[1] == ':');
    if (isAbs || repoRoot.isEmpty) return trimmed;
    final cleanRoot = repoRoot.replaceAll(RegExp(r'[\\/]+$'), '');
    final cleanRel = trimmed.replaceAll('/', '\\').replaceAll(RegExp(r'^\\+'), '');
    return '$cleanRoot\\$cleanRel';
  }

  /// Extracts a clean display name from a profile file path (strips directory and `.json`).
  static String fileBaseName(String path) {
    final parts = path.split(RegExp(r'[\\/]'));
    final fileName = parts.isNotEmpty ? parts.last : path;
    if (fileName.toLowerCase().endsWith('.json')) {
      return fileName.substring(0, fileName.length - 5);
    }
    return fileName;
  }

  /// Converts a user-entered profile name into a safe Windows `.json` filename.
  static String sanitizeFileName(String name) {
    final cleaned = name
        .trim()
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^[_.]+|[_.]+$'), '');
    final base = cleaned.isEmpty ? 'custom_profile' : cleaned;
    return base.toLowerCase().endsWith('.json') ? base : '$base.json';
  }

  /// Lists absolute paths of all `.json` files in `<repoRoot>\profiles\`, sorted with
  /// `arknights.json` first.
  static Future<List<String>> listProfilePaths(String repoRoot) async {
    if (repoRoot.isEmpty) return const [];
    final dir = Directory(profilesDir(repoRoot));
    if (!await dir.exists()) return const [];
    final paths = <String>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.json')) {
          paths.add(entity.path);
        }
      }
    } catch (_) {
      return const [];
    }
    paths.sort((a, b) {
      final aBase = fileBaseName(a).toLowerCase();
      final bBase = fileBaseName(b).toLowerCase();
      if (aBase == 'arknights' && bBase != 'arknights') return -1;
      if (bBase == 'arknights' && aBase != 'arknights') return 1;
      return aBase.compareTo(bBase);
    });
    return paths;
  }

  /// Lists `.json` files in `<repoRoot>\profiles\` along with their parsed profile name.
  static Future<List<KeymapProfileFileEntry>> listProfileEntries(
    String repoRoot,
  ) async {
    final paths = await listProfilePaths(repoRoot);
    final entries = <KeymapProfileFileEntry>[];
    for (final path in paths) {
      final base = fileBaseName(path);
      final loaded = await loadFromFile(path);
      entries.add(
        KeymapProfileFileEntry(
          path: path,
          fileName: '$base.json',
          displayName: loaded?.name ?? base,
        ),
      );
    }
    return entries;
  }

  /// Loads a UTF-8 JSON profile from disk, returning `null` if missing or invalid.
  static Future<KeymapProfileModel?> loadFromFile(String path) async {
    if (path.trim().isEmpty) return null;
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final raw = await file.readAsString(encoding: utf8);
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return KeymapProfileModel.fromJson(decoded);
      }
      if (decoded is Map) {
        return KeymapProfileModel.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Loads a profile from [path], falling back to [KeymapProfileModel.arknightsDefault].
  static Future<KeymapProfileModel> loadOrDefault(String path) async {
    return (await loadFromFile(path)) ?? KeymapProfileModel.arknightsDefault();
  }

  /// Saves this profile as pretty-formatted UTF-8 JSON to [path].
  Future<void> saveToFile(String path) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(toPrettyJson(), encoding: utf8, flush: true);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! KeymapProfileModel) return false;
    if (other.version != version ||
        other.name != name ||
        other.enabled != enabled ||
        other.toggleKey != toggleKey ||
        other.bindings.length != bindings.length) {
      return false;
    }
    for (int i = 0; i < bindings.length; i++) {
      if (other.bindings[i] != bindings[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        version,
        name,
        enabled,
        toggleKey,
        Object.hashAll(bindings),
      );
}
