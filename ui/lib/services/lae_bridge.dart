import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../models/emulator_config.dart';

class EnvironmentInfo {
  const EnvironmentInfo({
    this.repoRoot = '',
    this.adbExe = '',
    this.mumuCompatPath = '',
    this.hasCrosvm = false,
    this.hasIpcDll = false,
    this.hasMuMuManager = false,
    this.hasCrdroid13 = false,
    this.hasAndroid17 = false,
    this.hasWhpx = true,
    this.isPortable = false,
    this.hostRamMb = 16384,
  });

  final String repoRoot;
  final String adbExe;
  final String mumuCompatPath;
  final bool hasCrosvm;
  final bool hasIpcDll;
  final bool hasMuMuManager;
  final bool hasCrdroid13;
  final bool hasAndroid17;
  final bool hasWhpx;
  final bool isPortable;
  final int hostRamMb;

  bool hasProfileImage(String profileId) {
    if (profileId == 'crdroid13') return hasCrdroid13;
    if (profileId == 'android17') return hasAndroid17;
    return false;
  }

  factory EnvironmentInfo.fromMap(Map<Object?, Object?> map) {
    return EnvironmentInfo(
      repoRoot: (map['repoRoot'] as String?) ?? '',
      adbExe: (map['adbExe'] as String?) ?? '',
      mumuCompatPath: (map['mumuCompatPath'] as String?) ?? '',
      hasCrosvm: (map['hasCrosvm'] as bool?) ?? false,
      hasIpcDll: (map['hasIpcDll'] as bool?) ?? false,
      hasMuMuManager: (map['hasMuMuManager'] as bool?) ?? false,
      hasCrdroid13: (map['hasCrdroid13'] as bool?) ?? false,
      hasAndroid17: (map['hasAndroid17'] as bool?) ?? false,
      hasWhpx: (map['hasWhpx'] as bool?) ?? true,
      isPortable: (map['isPortable'] as bool?) ?? false,
      hostRamMb: (map['hostRamMb'] as num?)?.toInt() ?? 16384,
    );
  }
}

class PipeReply {
  const PipeReply({
    required this.ok,
    required this.reply,
    required this.rttMs,
  });

  final bool ok;
  final String reply;
  final double rttMs;

  Map<String, dynamic>? tryParseJson() {
    if (!ok || reply.isEmpty) return null;
    try {
      final decoded = jsonDecode(reply);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }
}

class ShmInfo {
  const ShmInfo({
    required this.available,
    required this.width,
    required this.height,
    required this.frameSeq,
    required this.postedFrameSeq,
  });

  final bool available;
  final int width;
  final int height;
  final int frameSeq;
  final int postedFrameSeq;
}

class ShmSnapshot {
  const ShmSnapshot({
    required this.width,
    required this.height,
    required this.rgba,
  });

  final int width;
  final int height;
  final Uint8List rgba;
}

class ScreenshotResult {
  const ScreenshotResult({
    required this.ok,
    required this.path,
    required this.width,
    required this.height,
    required this.error,
  });

  final bool ok;
  final String path;
  final int width;
  final int height;
  final String error;
}

class RecordingStatus {
  const RecordingStatus({
    this.ok = true,
    this.recording = false,
    this.elapsedMs = 0,
    this.framesWritten = 0,
    this.width = 0,
    this.height = 0,
    this.outputPath = '',
    this.error = '',
  });

  final bool ok;
  final bool recording;
  final int elapsedMs;
  final int framesWritten;
  final int width;
  final int height;
  final String outputPath;
  final String error;

  factory RecordingStatus.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const RecordingStatus(ok: false);
    return RecordingStatus(
      ok: (map['ok'] as bool?) ?? true,
      recording: (map['recording'] as bool?) ?? false,
      elapsedMs: (map['elapsedMs'] as num?)?.toInt() ?? 0,
      framesWritten: (map['framesWritten'] as num?)?.toInt() ?? 0,
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
      outputPath: (map['outputPath'] as String?) ?? '',
      error: (map['error'] as String?) ?? '',
    );
  }
}

class LaeBridge {
  LaeBridge() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static const MethodChannel _channel = MethodChannel('lae/native');

  void Function(int exitCode, bool wasRestart)? onVmExited;
  void Function(bool restart)? onShuttingDown;
  void Function(List<String> paths)? onApkFilesDropped;
  void Function(bool maximized)? onMaximizedChanged;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onVmExited':
        final map = call.arguments as Map<Object?, Object?>?;
        final exitCode = (map?['exitCode'] as int?) ?? 0;
        final wasRestart = (map?['wasRestart'] as bool?) ?? false;
        onVmExited?.call(exitCode, wasRestart);
        break;
      case 'onShuttingDown':
        final map = call.arguments as Map<Object?, Object?>?;
        final restart = (map?['restart'] as bool?) ?? false;
        onShuttingDown?.call(restart);
        break;
      case 'onApkFilesDropped':
        final list = call.arguments as List<Object?>?;
        if (list != null) {
          final paths = list.whereType<String>().toList();
          if (paths.isNotEmpty) {
            onApkFilesDropped?.call(paths);
          }
        }
        break;
      case 'onMaximizedChanged':
        final zoomed = call.arguments as bool?;
        if (zoomed != null) {
          onMaximizedChanged?.call(zoomed);
        }
        break;
    }
  }

  Future<void> applyTheme(bool dark) async {
    await _channel.invokeMethod<void>('applyTheme', {'dark': dark});
  }

  Future<void> showTooltip({
    required String text,
    required Rect anchorRect,
    String placement = 'left',
  }) async {
    await _channel.invokeMethod<void>('showTooltip', {
      'text': text,
      'x': anchorRect.left,
      'y': anchorRect.top,
      'w': anchorRect.width,
      'h': anchorRect.height,
      'placement': placement,
    });
  }

  Future<void> hideTooltip() async {
    await _channel.invokeMethod<void>('hideTooltip');
  }

  Future<String?> showPowerMenu(Offset anchorClient) async {
    return _channel.invokeMethod<String>('showPowerMenu', {
      'x': anchorClient.dx,
      'y': anchorClient.dy,
    });
  }

  Future<void> windowMinimize() async {
    await _channel.invokeMethod<void>('windowMinimize');
  }

  Future<bool> windowToggleMaximize() async {
    return await _channel.invokeMethod<bool>('windowToggleMaximize') ?? false;
  }

  Future<void> windowStartDrag() async {
    await _channel.invokeMethod<void>('windowStartDrag');
  }

  Future<void> windowRequestClose() async {
    await _channel.invokeMethod<void>('windowRequestClose');
  }

  Future<bool> isWindowMaximized() async {
    return await _channel.invokeMethod<bool>('isWindowMaximized') ?? false;
  }

  Future<void> setTitlebarReserve(double widthLogical) async {
    await _channel.invokeMethod<void>(
      'setTitlebarReserve',
      {'width': widthLogical},
    );
  }

  Future<EnvironmentInfo> getEnvironmentInfo() async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'getEnvironmentInfo',
    );
    return res == null ? const EnvironmentInfo() : EnvironmentInfo.fromMap(res);
  }

  Future<void> startVm({
    required EmulatorConfig config,
    required double titlebarH,
    required double railW,
  }) async {
    await _channel.invokeMethod<Map<Object?, Object?>>('startVm', {
      'instanceId': config.instanceId,
      'scriptRel': config.profile.scriptRel,
      'adbPort': config.adbPort,
      'cpus': config.cpus,
      'noSmt': config.pinPhysicalCores,
      'pinCores': config.pinPhysicalCores,
      'memMb': config.memMb,
      'displayW': config.displayW,
      'displayH': config.displayH,
      'displayR': config.displayR,
      'keymapPath': config.keymapPath,
      'titlebarH': titlebarH,
      'railW': railW,
    });
  }

  Future<void> setViewportState({
    required double titlebarH,
    required double railW,
    required bool showVm,
  }) async {
    await _channel.invokeMethod<void>('setViewportState', {
      'titlebarH': titlebarH,
      'railW': railW,
      'showVm': showVm,
    });
  }

  Future<void> shutdownVm({bool restart = false, bool force = false}) async {
    await _channel.invokeMethod<void>('shutdownVm', {
      'restart': restart,
      'force': force,
    });
  }

  Future<PipeReply> pipeCommand(
    int instanceId,
    Map<String, dynamic> payload,
  ) async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'pipeCommand',
      {
        'instanceId': instanceId,
        'json': jsonEncode(payload),
      },
    );
    return PipeReply(
      ok: (res?['ok'] as bool?) ?? false,
      reply: (res?['reply'] as String?) ?? '',
      rttMs: (res?['rttMs'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Future<ShmInfo> getShmInfo(int instanceId) async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'getShmInfo',
      {'instanceId': instanceId},
    );
    return ShmInfo(
      available: (res?['available'] as bool?) ?? false,
      width: (res?['width'] as int?) ?? 0,
      height: (res?['height'] as int?) ?? 0,
      frameSeq: (res?['frameSeq'] as int?) ?? 0,
      postedFrameSeq: (res?['postedFrameSeq'] as int?) ?? 0,
    );
  }

  Future<ShmSnapshot?> captureShmSnapshot(int instanceId) async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'captureShmSnapshot',
      {'instanceId': instanceId},
    );
    if (res == null) return null;
    final width = (res['width'] as int?) ?? 0;
    final height = (res['height'] as int?) ?? 0;
    final rgba = res['rgba'] as Uint8List?;
    if (width <= 0 || height <= 0 || rgba == null) return null;
    return ShmSnapshot(width: width, height: height, rgba: rgba);
  }

  Future<ScreenshotResult> saveShmScreenshot({
    required int instanceId,
    required String outputPath,
  }) async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'saveShmScreenshot',
      {
        'instanceId': instanceId,
        'outputPath': outputPath,
      },
    );
    return ScreenshotResult(
      ok: (res?['ok'] as bool?) ?? false,
      path: (res?['path'] as String?) ?? outputPath,
      width: (res?['width'] as int?) ?? 0,
      height: (res?['height'] as int?) ?? 0,
      error: (res?['error'] as String?) ?? '',
    );
  }

  Future<String?> pickApkFile() async {
    return _channel.invokeMethod<String>('pickApkFile');
  }

  Future<bool> openFolder(String path) async {
    return await _channel.invokeMethod<bool>('openFolder', {'path': path}) ??
        false;
  }

  Future<bool> isGamepadConnected() async {
    return await _channel.invokeMethod<bool>('isGamepadConnected') ?? false;
  }

  Future<RecordingStatus> startRecording({
    required int instanceId,
    required String outputPath,
    required int fps,
    required int bitrateMbps,
  }) async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'startRecording',
      {
        'instanceId': instanceId,
        'outputPath': outputPath,
        'fps': fps,
        'bitrateMbps': bitrateMbps,
      },
    );
    return RecordingStatus.fromMap(res);
  }

  Future<RecordingStatus> stopRecording() async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'stopRecording',
    );
    return RecordingStatus.fromMap(res);
  }

  Future<RecordingStatus> getRecordingStatus() async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'getRecordingStatus',
    );
    return RecordingStatus.fromMap(res);
  }

  Future<int> startShmTexture({
    required int instanceId,
    int fps = 30,
  }) async {
    return await _channel.invokeMethod<int>(
          'startShmTexture',
          {'instanceId': instanceId, 'fps': fps},
        ) ??
        -1;
  }

  Future<void> stopShmTexture() async {
    await _channel.invokeMethod<void>('stopShmTexture');
  }

  Future<void> updateHudOverlay({
    required List<Map<String, dynamic>> items,
    required double opacity,
    required bool visible,
  }) async {
    await _channel.invokeMethod<void>('updateHudOverlay', {
      'items': items,
      'opacity': opacity,
      'visible': visible,
    });
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}

class AdbService {
  static String _serial(int port) => '127.0.0.1:$port';

  static bool _isConnectionError(ProcessResult res) {
    final err = res.stderr is String ? (res.stderr as String).toLowerCase() : '';
    final out = res.stdout is String ? (res.stdout as String).toLowerCase() : '';
    return err.contains('offline') ||
        err.contains('not found') ||
        err.contains('closed') ||
        out.contains('offline') ||
        out.contains('not found');
  }

  static Future<bool> reconnect(String adbExe, int port) async {
    if (adbExe.isEmpty) return false;
    final serial = _serial(port);
    try {
      await Process.run(adbExe, ['disconnect', serial]);
      final res = await Process.run(adbExe, ['connect', serial]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _ensureConnected(String adbExe, int port) async {
    if (adbExe.isEmpty) return false;
    final serial = _serial(port);
    try {
      final listRes = await Process.run(adbExe, ['devices']);
      if (listRes.exitCode == 0) {
        final out = listRes.stdout as String;
        for (final rawLine in out.split(RegExp(r'\r?\n'))) {
          final line = rawLine.trim();
          if (line.startsWith(serial)) {
            if (line.contains('\tdevice')) {
              return true;
            }
            if (line.contains('\toffline')) {
              return await reconnect(adbExe, port);
            }
          }
        }
      }
      final res = await Process.run(adbExe, ['connect', serial]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> sendKeyEvent(String adbExe, int port, int keyCode) async {
    if (adbExe.isEmpty) return false;
    await _ensureConnected(adbExe, port);
    final args = ['-s', _serial(port), 'shell', 'input', 'keyevent', '$keyCode'];
    try {
      var res = await Process.run(adbExe, args);
      if (res.exitCode != 0 && _isConnectionError(res)) {
        await reconnect(adbExe, port);
        res = await Process.run(adbExe, args);
      }
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Future<(bool, String)> installApk(
    String adbExe,
    int port,
    String apkPath,
  ) async {
    if (adbExe.isEmpty) {
      return (false, '未找到 adb.exe');
    }
    await _ensureConnected(adbExe, port);
    final args = ['-s', _serial(port), 'install', '-r', apkPath];
    try {
      var res = await Process.run(adbExe, args);
      if (res.exitCode != 0 && _isConnectionError(res)) {
        await reconnect(adbExe, port);
        res = await Process.run(adbExe, args);
      }
      if (res.exitCode == 0) {
        return (true, '安装成功');
      }
      final err = (res.stderr as String).trim();
      final out = (res.stdout as String).trim();
      return (false, err.isNotEmpty ? err : (out.isNotEmpty ? out : '安装失败'));
    } catch (e) {
      return (false, e.toString());
    }
  }

  static Future<String?> readLastCrosvmError(
    String repoRoot,
    String logDirName,
  ) async {
    if (repoRoot.isEmpty || logDirName.isEmpty) return null;
    try {
      final file = File('$repoRoot\\logs\\$logDirName\\main_syslog.log');
      if (!await file.exists()) return null;
      final len = await file.length();
      const tailBytes = 16384;
      final start = len > tailBytes ? len - tailBytes : 0;
      final raf = await file.open();
      try {
        await raf.setPosition(start);
        final bytes = await raf.read(len - start);
        final text = utf8.decode(bytes, allowMalformed: true);
        final lines = text.split(RegExp(r'\r?\n'));
        int errIdx = -1;
        for (int i = lines.length - 1; i >= 0; i--) {
          if (lines[i].contains('ERROR crosvm]')) {
            errIdx = i;
            break;
          }
        }
        if (errIdx < 0) return null;
        final buf = <String>[lines[errIdx].trim()];
        for (int j = errIdx + 1; j < lines.length && j <= errIdx + 4; j++) {
          final l = lines[j].trim();
          if (l.isEmpty) continue;
          if (l.startsWith('[')) break;
          buf.add(l);
        }
        return buf.join('\n');
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<bool> fallbackScreenshot(
    String adbExe,
    int port,
    String outputPath,
  ) async {
    if (adbExe.isEmpty) return false;
    await _ensureConnected(adbExe, port);
    try {
      final file = File(outputPath);
      await file.parent.create(recursive: true);
      final proc = await Process.run(
        adbExe,
        ['-s', _serial(port), 'exec-out', 'screencap', '-p'],
        stdoutEncoding: null,
      );
      if (proc.exitCode != 0) return false;
      final bytes = proc.stdout as List<int>;
      if (bytes.length < 16) return false;
      await file.writeAsBytes(bytes, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }
}
