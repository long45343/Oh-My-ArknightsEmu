import 'dart:convert';
import 'dart:io';

class VmProfile {
  const VmProfile({
    required this.id,
    required this.displayName,
    required this.scriptRel,
    required this.logDirName,
  });

  final String id;
  final String displayName;
  final String scriptRel;
  final String logDirName;

  static const VmProfile crdroid13 = VmProfile(
    id: 'crdroid13',
    displayName: 'crDroid 13.1',
    scriptRel: r'scripts\launch\launch-crdroid13.ps1',
    logDirName: 'crdroid13',
  );

  static const VmProfile android17 = VmProfile(
    id: 'android17',
    displayName: 'Android 17',
    scriptRel: r'scripts\launch\launch-a17.ps1',
    logDirName: 'a17-digitalis',
  );

  static const List<VmProfile> all = [crdroid13, android17];

  static VmProfile byId(String id) {
    for (final p in all) {
      if (p.id == id) return p;
    }
    return crdroid13;
  }
}

class EmulatorConfig {
  const EmulatorConfig({
    this.instanceId = 0,
    this.profileId = 'crdroid13',
    this.darkMode = true,
    this.cpus = 4,
    this.pinPhysicalCores = true,
    this.memMb = 8192,
    this.displayW = 1600,
    this.displayH = 900,
    this.displayR = 60,
    this.adbPort = 6520,
    this.keymapEnabled = false,
    this.keymapPath = defaultKeymapPath,
    this.hudVisible = true,
    this.hudOpacity = 0.55,
    this.recordFps = 60,
    this.recordBitrateMbps = 16,
    this.railCollapsed = false,
  });

  static const String defaultKeymapPath = r'profiles\arknights.json';

  final int instanceId;
  final String profileId;
  final bool darkMode;
  final int cpus;
  final bool pinPhysicalCores;
  final int memMb;
  final int displayW;
  final int displayH;
  final int displayR;
  final int adbPort;
  final bool keymapEnabled;
  final String keymapPath;
  final bool hudVisible;
  final double hudOpacity;
  final int recordFps;
  final int recordBitrateMbps;
  final bool railCollapsed;

  VmProfile get profile => VmProfile.byId(profileId);
  String get resolutionLabel => '$displayW×$displayH';

  bool requiresRestart(EmulatorConfig active) {
    return profileId != active.profileId ||
        cpus != active.cpus ||
        pinPhysicalCores != active.pinPhysicalCores ||
        memMb != active.memMb ||
        displayW != active.displayW ||
        displayH != active.displayH ||
        displayR != active.displayR;
  }

  EmulatorConfig copyWith({
    int? instanceId,
    String? profileId,
    bool? darkMode,
    int? cpus,
    bool? pinPhysicalCores,
    int? memMb,
    int? displayW,
    int? displayH,
    int? displayR,
    int? adbPort,
    bool? keymapEnabled,
    String? keymapPath,
    bool? hudVisible,
    double? hudOpacity,
    int? recordFps,
    int? recordBitrateMbps,
    bool? railCollapsed,
  }) {
    return EmulatorConfig(
      instanceId: instanceId ?? this.instanceId,
      profileId: profileId ?? this.profileId,
      darkMode: darkMode ?? this.darkMode,
      cpus: cpus ?? this.cpus,
      pinPhysicalCores: pinPhysicalCores ?? this.pinPhysicalCores,
      memMb: memMb ?? this.memMb,
      displayW: displayW ?? this.displayW,
      displayH: displayH ?? this.displayH,
      displayR: displayR ?? this.displayR,
      adbPort: adbPort ?? this.adbPort,
      keymapEnabled: keymapEnabled ?? this.keymapEnabled,
      keymapPath: keymapPath ?? this.keymapPath,
      hudVisible: hudVisible ?? this.hudVisible,
      hudOpacity: hudOpacity ?? this.hudOpacity,
      recordFps: recordFps ?? this.recordFps,
      recordBitrateMbps: recordBitrateMbps ?? this.recordBitrateMbps,
      railCollapsed: railCollapsed ?? this.railCollapsed,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'instanceId': instanceId,
      'profileId': profileId,
      'darkMode': darkMode,
      'cpus': cpus,
      'pinPhysicalCores': pinPhysicalCores,
      'memMb': memMb,
      'displayW': displayW,
      'displayH': displayH,
      'displayR': displayR,
      'adbPort': adbPort,
      'keymapEnabled': keymapEnabled,
      'keymapPath': keymapPath,
      'hudVisible': hudVisible,
      'hudOpacity': hudOpacity,
      'recordFps': recordFps,
      'recordBitrateMbps': recordBitrateMbps,
      'railCollapsed': railCollapsed,
    };
  }

  factory EmulatorConfig.fromJson(Map<String, dynamic> json) {
    final rawKeymapPath = (json['keymapPath'] as String?)?.trim() ?? '';
    final rawHudOpacity = (json['hudOpacity'] as num?)?.toDouble() ?? 0.55;
    final rawRecordFps = (json['recordFps'] as num?)?.toInt() ?? 60;
    final rawBitrate = (json['recordBitrateMbps'] as num?)?.toInt() ?? 16;

    return EmulatorConfig(
      instanceId: (json['instanceId'] as num?)?.toInt() ?? 0,
      profileId: (json['profileId'] as String?) ?? 'crdroid13',
      darkMode: (json['darkMode'] as bool?) ?? true,
      cpus: (json['cpus'] as num?)?.toInt() ?? 4,
      pinPhysicalCores: (json['pinPhysicalCores'] as bool?) ?? true,
      memMb: (json['memMb'] as num?)?.toInt() ?? 8192,
      displayW: (json['displayW'] as num?)?.toInt() ?? 1600,
      displayH: (json['displayH'] as num?)?.toInt() ?? 900,
      displayR: (json['displayR'] as num?)?.toInt() ?? 60,
      adbPort: (json['adbPort'] as num?)?.toInt() ?? 6520,
      keymapEnabled: (json['keymapEnabled'] as bool?) ?? false,
      keymapPath: rawKeymapPath.isEmpty ? defaultKeymapPath : rawKeymapPath,
      hudVisible: (json['hudVisible'] as bool?) ?? true,
      hudOpacity: rawHudOpacity.clamp(0.2, 0.95).toDouble(),
      recordFps: rawRecordFps == 30 ? 30 : 60,
      recordBitrateMbps: rawBitrate.clamp(4, 48).toInt(),
      railCollapsed: (json['railCollapsed'] as bool?) ?? false,
    );
  }

  static String configFilePath(String repoRoot) {
    return '$repoRoot\\cache\\lae_ui_config.json';
  }

  static Future<EmulatorConfig> loadFromDisk(
    String repoRoot, {
    int defaultMemMb = 8192,
  }) async {
    if (repoRoot.isEmpty) return EmulatorConfig(memMb: defaultMemMb);
    try {
      final file = File(configFilePath(repoRoot));
      if (!await file.exists()) return EmulatorConfig(memMb: defaultMemMb);
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return EmulatorConfig.fromJson(decoded);
      }
    } catch (_) {
      // Fall back to defaults on corrupt or unreadable config.
    }
    return EmulatorConfig(memMb: defaultMemMb);
  }

  Future<void> saveToDisk(String repoRoot) async {
    if (repoRoot.isEmpty) return;
    try {
      final file = File(configFilePath(repoRoot));
      await file.parent.create(recursive: true);
      const encoder = JsonEncoder.withIndent('  ');
      await file.writeAsString('${encoder.convert(toJson())}\n');
    } catch (_) {
      // Best-effort persistence.
    }
  }
}
