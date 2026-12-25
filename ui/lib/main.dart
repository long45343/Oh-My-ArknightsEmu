import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'models/emulator_config.dart';
import 'models/keymap_model.dart';
import 'services/lae_bridge.dart';
import 'theme/win11_theme.dart';
import 'widgets/keymap_editor.dart';
import 'widgets/settings_dialog.dart';
import 'widgets/win11_controls.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LaeApp());
}

enum VmState { initializing, booting, running, shuttingDown, error }

class LaeApp extends StatelessWidget {
  const LaeApp({super.key, this.autoStartVm = true});

  final bool autoStartVm;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Oh-My-ArknightsEmu',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        fontFamily: Win11Palette.fontFamily,
        fontFamilyFallback: Win11Palette.fontFallback,
      ),
      home: EmulatorShellPage(autoStartVm: autoStartVm),
    );
  }
}

class EmulatorShellPage extends StatefulWidget {
  const EmulatorShellPage({super.key, this.autoStartVm = true});

  final bool autoStartVm;

  @override
  State<EmulatorShellPage> createState() => _EmulatorShellPageState();
}

class _EmulatorShellPageState extends State<EmulatorShellPage> {
  static const double _titlebarH = 32.0;
  static const double _railW = 44.0;

  final LaeBridge _bridge = LaeBridge();
  final GlobalKey _powerBtnKey = GlobalKey();

  EmulatorConfig _config = const EmulatorConfig();
  EmulatorConfig _activeConfig = const EmulatorConfig();
  EnvironmentInfo _envInfo = const EnvironmentInfo();
  VmState _vmState = VmState.initializing;
  String _bootStatus = '正在准备运行环境...';
  String _errorMessage = '';

  bool _isMaximized = false;
  bool _settingsOpen = false;
  bool _keymapEditorOpen = false;
  int _autoRetryCount = 0;

  ui.Image? _settingsBackdrop;
  ui.Image? _editorFallbackImage;
  int? _liveTextureId;

  KeymapProfileModel _keymapProfile = KeymapProfileModel.arknightsDefault();
  List<String> _profileFiles = const [];
  String _activeProfilePath = '';
  bool _bootKeymapLoaded = false;
  bool _gamepadConnected = false;

  bool _isRecording = false;
  bool _recordingBusy = false;
  int _recordingElapsedMs = 0;
  bool _recordDotBright = true;

  ShmInfo _shmInfo = const ShmInfo(
    available: false,
    width: 0,
    height: 0,
    frameSeq: 0,
    postedFrameSeq: 0,
  );
  bool _pipeReachable = false;
  double _pipeRttMs = 0.0;

  Timer? _pollTimer;
  Timer? _toastTimer;
  Timer? _retryTimer;
  Timer? _recordingTimer;
  DateTime? _surfaceReadyAt;
  String? _toastMessage;

  Win11Palette get _palette =>
      _config.darkMode ? Win11Palette.dark : Win11Palette.light;

  double get _currentRailW => _config.railCollapsed ? 0.0 : _railW;

  @override
  void initState() {
    super.initState();
    _bridge.onVmExited = _handleVmExited;
    _bridge.onShuttingDown = _handleShuttingDown;
    _bridge.onApkFilesDropped = _handleApkFilesDropped;
    _bridge.onMaximizedChanged = (zoomed) {
      if (mounted) setState(() => _isMaximized = zoomed);
    };

    if (widget.autoStartVm) {
      unawaited(_bootstrap());
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _toastTimer?.cancel();
    _retryTimer?.cancel();
    _recordingTimer?.cancel();
    _settingsBackdrop?.dispose();
    _editorFallbackImage?.dispose();
    _bridge.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    try {
      final env = await _bridge.getEnvironmentInfo();
      final defaultMemMb =
          (env.hostRamMb > 0 && env.hostRamMb < 14000) ? 4096 : 8192;
      final loaded = await EmulatorConfig.loadFromDisk(
        env.repoRoot,
        defaultMemMb: defaultMemMb,
      );
      final zoomed = await _bridge.isWindowMaximized();
      final gamepad = await _bridge.isGamepadConnected();
      final resolvedProfilePath =
          KeymapProfileModel.resolvePath(env.repoRoot, loaded.keymapPath);
      final profile = await KeymapProfileModel.loadOrDefault(resolvedProfilePath);
      final files = await KeymapProfileModel.listProfilePaths(env.repoRoot);
      if (!mounted) return;
      setState(() {
        _envInfo = env;
        _config = loaded;
        _activeConfig = loaded;
        _isMaximized = zoomed;
        _gamepadConnected = gamepad;
        _activeProfilePath = resolvedProfilePath;
        _keymapProfile = profile;
        _profileFiles = files;
      });
      await _bridge.applyTheme(_config.darkMode);
      await _syncTitlebarReserve();
      await _launchVm();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _vmState = VmState.error;
        _errorMessage = '初始化失败：$e';
      });
    }
  }

  Future<void> _syncTitlebarReserve() async {
    // 3 * 46px caption buttons = 138px; add 40px when rail expand button is shown,
    // and 82px when the interactive recording badge is visible.
    final reserve = 138.0 +
        (_config.railCollapsed ? 40.0 : 0.0) +
        (_isRecording ? 82.0 : 0.0);
    await _bridge.setTitlebarReserve(reserve);
  }

  Future<void> _launchVm() async {
    if (_envInfo.repoRoot.isEmpty) {
      setState(() {
        _vmState = VmState.error;
        _errorMessage = '未找到运行目录（scripts\\launch\\common.ps1）。';
      });
      return;
    }
    if (!_envInfo.hasWhpx) {
      setState(() {
        _vmState = VmState.error;
        _errorMessage =
            '未检测到 Windows 虚拟机监控程序平台（WHPX）。\n请打开「控制面板 → 程序 → 启用或关闭 Windows 功能」，勾选「Windows 虚拟机监控程序平台」并重启电脑后再启动。';
      });
      return;
    }
    if (!_envInfo.hasCrosvm) {
      setState(() {
        _vmState = VmState.error;
        _errorMessage = '未找到 crosvm.exe，请检查 bin 目录是否完整。';
      });
      return;
    }
    if (!_envInfo.hasProfileImage(_config.profileId)) {
      final hint = _envInfo.isPortable
          ? '请确认 images\\disk.qcow2 等镜像文件已解压完整。'
          : '请在设置中切换已安装的镜像。';
      setState(() {
        _vmState = VmState.error;
        _errorMessage = '未找到镜像 ${_config.profile.displayName} 的磁盘文件，$hint';
      });
      return;
    }

    _pollTimer?.cancel();
    _retryTimer?.cancel();
    _surfaceReadyAt = null;
    _bootKeymapLoaded = false;
    setState(() {
      _activeConfig = _config;
      _vmState = VmState.booting;
      _bootStatus = '正在启动 ${_config.profile.displayName}...';
      _errorMessage = '';
      _pipeReachable = false;
    });

    await _bridge.setViewportState(
      titlebarH: _titlebarH,
      railW: _currentRailW,
      showVm: false,
    );
    await _syncHudOverlay();

    try {
      await _bridge.startVm(
        config: _config,
        titlebarH: _titlebarH,
        railW: _currentRailW,
      );
      _startStatusPolling();
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _vmState = VmState.error;
        _errorMessage = '启动失败：${e.message ?? e.code}';
      });
    }
  }

  void _startStatusPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 150),
      (_) => unawaited(_pollVmStatus()),
    );
  }

  Future<void> _pollVmStatus() async {
    if (!mounted) return;
    if (_vmState != VmState.booting && _vmState != VmState.running) return;

    final reply = await _bridge.pipeCommand(
      _activeConfig.instanceId,
      {'cmd': 'status'},
    );
    final shm = await _bridge.getShmInfo(_activeConfig.instanceId);
    if (!mounted) return;

    final parsed = reply.tryParseJson();
    final surfaceReady = (parsed?['surface_ready'] as bool?) ?? false;
    final remoteKeymapEnabled = parsed?['keymap_enabled'] as bool?;

    bool gamepadNow = _gamepadConnected;
    if (_settingsOpen) {
      gamepadNow = await _bridge.isGamepadConnected();
      if (!mounted) return;
    }

    setState(() {
      _pipeReachable = reply.ok;
      _pipeRttMs = reply.rttMs;
      _shmInfo = shm;
      _gamepadConnected = gamepadNow;
    });

    if (_vmState == VmState.running &&
        _bootKeymapLoaded &&
        remoteKeymapEnabled != null &&
        remoteKeymapEnabled != _config.keymapEnabled) {
      final synced = _config.copyWith(keymapEnabled: remoteKeymapEnabled);
      setState(() => _config = synced);
      unawaited(synced.saveToDisk(_envInfo.repoRoot));
      unawaited(_syncHudOverlay());
    }

    if (_vmState == VmState.booting) {
      if (reply.ok && !surfaceReady) {
        setState(() => _bootStatus = '正在初始化显示表面...');
      } else if (surfaceReady) {
        _surfaceReadyAt ??= DateTime.now();
        final elapsedMs =
            DateTime.now().difference(_surfaceReadyAt!).inMilliseconds;
        if (shm.postedFrameSeq > 0 || elapsedMs >= 600) {
          _autoRetryCount = 0;
          setState(() {
            _vmState = VmState.running;
          });
          unawaited(AdbService.reconnect(_envInfo.adbExe, _activeConfig.adbPort));
          if (!_settingsOpen && !_keymapEditorOpen) {
            await _bridge.setViewportState(
              titlebarH: _titlebarH,
              railW: _currentRailW,
              showVm: true,
            );
          }
          unawaited(_applyKeymapAfterBoot());
          // Keep polling slower while running for live MAA status & F1 hotkey sync.
          _pollTimer?.cancel();
          _pollTimer = Timer.periodic(
            const Duration(seconds: 2),
            (_) => unawaited(_pollVmStatus()),
          );
        } else {
          setState(() => _bootStatus = '正在等待 Android 首帧...');
        }
      }
    }
  }

  Future<void> _applyKeymapAfterBoot() async {
    final resolvedPath =
        KeymapProfileModel.resolvePath(_envInfo.repoRoot, _config.keymapPath);
    final profile = await KeymapProfileModel.loadOrDefault(resolvedPath);
    if (!mounted || _vmState != VmState.running) return;
    setState(() {
      _activeProfilePath = resolvedPath;
      _keymapProfile = profile;
    });

    final file = File(resolvedPath);
    if (await file.exists()) {
      await _bridge.pipeCommand(_activeConfig.instanceId, {
        'cmd': 'load_keymap',
        'path': resolvedPath,
      });
    } else {
      await _bridge.pipeCommand(_activeConfig.instanceId, {
        'cmd': 'set_keymap',
        'profile': profile.toJson(),
      });
    }
    await _bridge.pipeCommand(_activeConfig.instanceId, {
      'cmd': 'set_keymap_enabled',
      'enabled': _config.keymapEnabled,
    });
    _bootKeymapLoaded = true;
    await _syncHudOverlay();
  }

  Future<void> _syncHudOverlay() async {
    final shouldShow = _vmState == VmState.running &&
        !_settingsOpen &&
        !_keymapEditorOpen &&
        _config.keymapEnabled &&
        _config.hudVisible;
    await _bridge.updateHudOverlay(
      items: _keymapProfile.toHudItems(),
      opacity: _config.hudOpacity,
      visible: shouldShow,
    );
  }

  void _resetRecordingState() {
    _recordingTimer?.cancel();
    _recordingTimer = null;
    if (_isRecording) {
      _isRecording = false;
      _recordingElapsedMs = 0;
      unawaited(_syncTitlebarReserve());
    }
  }

  void _handleShuttingDown(bool restart) {
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    _resetRecordingState();
    _bootKeymapLoaded = false;
    if (_keymapEditorOpen) {
      unawaited(_bridge.stopShmTexture());
      _editorFallbackImage?.dispose();
      _editorFallbackImage = null;
    }
    if (!mounted) return;
    setState(() {
      _settingsOpen = false;
      _keymapEditorOpen = false;
      _liveTextureId = null;
      _vmState = VmState.shuttingDown;
      _bootStatus = restart ? '正在重启，等待 Android 安全退出...' : '正在安全关机，等待 Android 退出...';
    });
    unawaited(_syncHudOverlay());
  }

  void _handleVmExited(int exitCode, bool wasRestart) {
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    _resetRecordingState();
    _bootKeymapLoaded = false;
    if (_keymapEditorOpen) {
      unawaited(_bridge.stopShmTexture());
      _editorFallbackImage?.dispose();
      _editorFallbackImage = null;
    }
    if (!mounted) return;
    if (_keymapEditorOpen || _settingsOpen) {
      setState(() {
        _keymapEditorOpen = false;
        _liveTextureId = null;
      });
    }
    unawaited(_syncHudOverlay());
    if (wasRestart) {
      _autoRetryCount = 0;
      unawaited(_launchVm());
      return;
    }
    unawaited(_diagnoseVmExit(exitCode));
  }

  Future<void> _diagnoseVmExit(int exitCode) async {
    final errDetail = await AdbService.readLastCrosvmError(
      _envInfo.repoRoot,
      _activeConfig.profile.logDirName,
    );
    if (!mounted) return;

    final isMemoryCommitErr = errDetail != null &&
        (errDetail.contains('os error 1450') ||
            errDetail.contains('failed to create guest memory'));
    if (isMemoryCommitErr && _autoRetryCount < 1) {
      _autoRetryCount++;
      setState(() {
        _vmState = VmState.booting;
        _bootStatus = '系统虚拟内存扩容中，2 秒后自动重试启动...';
      });
      _retryTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) unawaited(_launchVm());
      });
      return;
    }

    final hexCode = exitCode != 0
        ? ' (0x${(exitCode & 0xFFFFFFFF).toRadixString(16).toUpperCase()})'
        : '';
    String msg = '模拟器进程已退出（退出码 $exitCode$hexCode）。';
    if (isMemoryCommitErr) {
      msg = '系统虚拟内存资源不足（os error 1450），请关闭部分占用内存的程序后点击重试。\n$msg';
    } else if (errDetail != null && errDetail.isNotEmpty) {
      msg = '$msg\n$errDetail';
    }
    setState(() {
      _vmState = VmState.error;
      _errorMessage = msg;
    });
  }

  Future<void> _updateConfig(EmulatorConfig next) async {
    final themeChanged = next.darkMode != _config.darkMode;
    final hudChanged = next.hudVisible != _config.hudVisible ||
        (next.hudOpacity - _config.hudOpacity).abs() > 0.001;
    setState(() => _config = next);
    await next.saveToDisk(_envInfo.repoRoot);
    if (themeChanged) {
      await _bridge.applyTheme(next.darkMode);
    }
    if (hudChanged) {
      await _syncHudOverlay();
    }
  }

  Future<void> _toggleRail() async {
    final next = _config.copyWith(railCollapsed: !_config.railCollapsed);
    setState(() => _config = next);
    await next.saveToDisk(_envInfo.repoRoot);
    await _syncTitlebarReserve();
    if (_vmState == VmState.running && !_settingsOpen && !_keymapEditorOpen) {
      await _bridge.setViewportState(
        titlebarH: _titlebarH,
        railW: _currentRailW,
        showVm: true,
      );
    }
  }

  Future<void> _openSettings() async {
    if (_settingsOpen) return;
    if (_keymapEditorOpen) {
      await _closeKeymapEditor();
    }
    unawaited(_bridge.hideTooltip());

    ui.Image? snapshotImage;
    if (_vmState == VmState.running) {
      final snap = await _bridge.captureShmSnapshot(_activeConfig.instanceId);
      if (snap != null) {
        snapshotImage = await _decodeRgba(snap.rgba, snap.width, snap.height);
      }
    }
    final gamepad = await _bridge.isGamepadConnected();

    if (!mounted) {
      snapshotImage?.dispose();
      return;
    }

    _settingsBackdrop?.dispose();
    setState(() {
      _settingsBackdrop = snapshotImage;
      _gamepadConnected = gamepad;
      _settingsOpen = true;
    });

    await _bridge.setViewportState(
      titlebarH: _titlebarH,
      railW: _currentRailW,
      showVm: false,
    );
    await _syncHudOverlay();
    unawaited(_pollVmStatus());
  }

  Future<void> _closeSettings() async {
    if (!_settingsOpen) return;
    setState(() {
      _settingsOpen = false;
    });
    _settingsBackdrop?.dispose();
    _settingsBackdrop = null;

    if (_vmState == VmState.running && !_keymapEditorOpen) {
      await _bridge.setViewportState(
        titlebarH: _titlebarH,
        railW: _currentRailW,
        showVm: true,
      );
      await _syncHudOverlay();
    }
  }

  Future<void> _openKeymapEditor() async {
    if (_keymapEditorOpen) return;
    unawaited(_bridge.hideTooltip());

    if (_settingsOpen) {
      setState(() => _settingsOpen = false);
      _settingsBackdrop?.dispose();
      _settingsBackdrop = null;
    }

    final resolvedPath =
        KeymapProfileModel.resolvePath(_envInfo.repoRoot, _config.keymapPath);
    final profile = await KeymapProfileModel.loadOrDefault(resolvedPath);
    final files = await KeymapProfileModel.listProfilePaths(_envInfo.repoRoot);

    int? textureId;
    ui.Image? fallback;
    if (_vmState == VmState.running) {
      final tid = await _bridge.startShmTexture(
        instanceId: _activeConfig.instanceId,
        fps: 30,
      );
      if (tid >= 0) {
        textureId = tid;
      } else {
        final snap = await _bridge.captureShmSnapshot(_activeConfig.instanceId);
        if (snap != null) {
          fallback = await _decodeRgba(snap.rgba, snap.width, snap.height);
        }
      }
    }

    if (!mounted) {
      fallback?.dispose();
      if (textureId != null) unawaited(_bridge.stopShmTexture());
      return;
    }

    _editorFallbackImage?.dispose();
    setState(() {
      _activeProfilePath = resolvedPath;
      _keymapProfile = profile;
      _profileFiles = files;
      _liveTextureId = textureId;
      _editorFallbackImage = fallback;
      _keymapEditorOpen = true;
    });

    await _bridge.setViewportState(
      titlebarH: _titlebarH,
      railW: _currentRailW,
      showVm: false,
    );
    await _syncHudOverlay();
  }

  Future<void> _handleSelectProfileFile(String path) async {
    final loaded = await KeymapProfileModel.loadOrDefault(path);
    if (!mounted) return;
    setState(() {
      _activeProfilePath = path;
      _keymapProfile = loaded;
    });
  }

  String _toStoredKeymapPath(String absolutePath) {
    final root = _envInfo.repoRoot.replaceAll(RegExp(r'[\\/]+$'), '');
    if (root.isNotEmpty &&
        absolutePath.toLowerCase().startsWith('${root.toLowerCase()}\\')) {
      return absolutePath.substring(root.length + 1);
    }
    return absolutePath;
  }

  Future<void> _handleKeymapEditorSave(
    KeymapProfileModel profile,
    String? newFileName,
  ) async {
    String targetPath;
    if (newFileName != null && newFileName.trim().isNotEmpty) {
      final cleanName = KeymapProfileModel.sanitizeFileName(newFileName);
      targetPath = '${KeymapProfileModel.profilesDir(_envInfo.repoRoot)}\\$cleanName';
    } else if (_activeProfilePath.isNotEmpty) {
      targetPath = _activeProfilePath;
    } else {
      targetPath = KeymapProfileModel.defaultArknightsPath(_envInfo.repoRoot);
    }

    final enabledProfile = profile.copyWith(enabled: true);
    try {
      await enabledProfile.saveToFile(targetPath);
    } catch (e) {
      _showToast('保存键位文件失败：$e');
      return;
    }

    final files = await KeymapProfileModel.listProfilePaths(_envInfo.repoRoot);
    final storedPath = _toStoredKeymapPath(targetPath);
    final nextConfig = _config.copyWith(
      keymapPath: storedPath,
      keymapEnabled: true,
    );
    await nextConfig.saveToDisk(_envInfo.repoRoot);

    if (_vmState == VmState.running) {
      await _bridge.pipeCommand(_activeConfig.instanceId, {
        'cmd': 'set_keymap',
        'profile': enabledProfile.toJson(),
      });
      await _bridge.pipeCommand(_activeConfig.instanceId, {
        'cmd': 'set_keymap_enabled',
        'enabled': true,
      });
    }

    await _bridge.stopShmTexture();
    if (!mounted) return;
    _editorFallbackImage?.dispose();
    _editorFallbackImage = null;

    setState(() {
      _config = nextConfig;
      _activeProfilePath = targetPath;
      _keymapProfile = enabledProfile;
      _profileFiles = files;
      _liveTextureId = null;
      _keymapEditorOpen = false;
    });

    if (_vmState == VmState.running) {
      await _bridge.setViewportState(
        titlebarH: _titlebarH,
        railW: _currentRailW,
        showVm: true,
      );
    }
    await _syncHudOverlay();
    _showToast('键位方案「${enabledProfile.name}」已保存并生效');
  }

  Future<void> _closeKeymapEditor() async {
    if (!_keymapEditorOpen) return;
    await _bridge.stopShmTexture();
    if (!mounted) return;
    _editorFallbackImage?.dispose();
    _editorFallbackImage = null;

    setState(() {
      _keymapEditorOpen = false;
      _liveTextureId = null;
    });

    if (_vmState == VmState.running && !_settingsOpen) {
      await _bridge.setViewportState(
        titlebarH: _titlebarH,
        railW: _currentRailW,
        showVm: true,
      );
      await _syncHudOverlay();
    }
  }

  Future<ui.Image?> _decodeRgba(Uint8List rgba, int width, int height) {
    final completer = Completer<ui.Image?>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      (img) => completer.complete(img),
    );
    return completer.future;
  }

  Future<void> _toggleKeymap(bool enabled) async {
    await _updateConfig(_config.copyWith(keymapEnabled: enabled));
    if (_vmState == VmState.running) {
      await _bridge.pipeCommand(_activeConfig.instanceId, {
        'cmd': 'set_keymap_enabled',
        'enabled': enabled,
      });
    }
    await _syncHudOverlay();
    _showToast(enabled ? '按键映射已开启' : '按键映射已暂停');
  }

  Future<void> _toggleRecording() async {
    if (_recordingBusy) return;
    if (!_isRecording) {
      if (_envInfo.repoRoot.isEmpty) {
        _showToast('未定位到保存目录');
        return;
      }
      if (_vmState != VmState.running) {
        _showToast('请等待模拟器启动完成后再开始录屏');
        return;
      }
      _recordingBusy = true;
      try {
        final now = DateTime.now();
        String two(int n) => n.toString().padLeft(2, '0');
        final stamp =
            '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
        final outputPath = '${_envInfo.repoRoot}\\videos\\lae_$stamp.mp4';
        final res = await _bridge.startRecording(
          instanceId: _activeConfig.instanceId,
          outputPath: outputPath,
          fps: _config.recordFps,
          bitrateMbps: _config.recordBitrateMbps,
        );
        if (!mounted) return;
        if (res.ok && res.recording) {
          setState(() {
            _isRecording = true;
            _recordingElapsedMs = 0;
            _recordDotBright = true;
          });
          await _syncTitlebarReserve();
          _recordingTimer?.cancel();
          _recordingTimer = Timer.periodic(
            const Duration(milliseconds: 500),
            (_) => unawaited(_tickRecordingStatus()),
          );
          _showToast(
            '开始录屏（${_config.recordFps} fps · ${_config.recordBitrateMbps} Mbps）',
          );
        } else {
          final reason = res.error.isNotEmpty ? res.error : '请确认画面已就绪';
          _showToast('无法开始录屏（$reason）');
        }
      } finally {
        _recordingBusy = false;
      }
    } else {
      _recordingBusy = true;
      try {
        final res = await _bridge.stopRecording();
        _recordingTimer?.cancel();
        _recordingTimer = null;
        if (!mounted) return;
        setState(() {
          _isRecording = false;
          _recordingElapsedMs = 0;
        });
        await _syncTitlebarReserve();
        final fileName = res.outputPath.isNotEmpty
            ? res.outputPath.split(RegExp(r'[\\/]')).last
            : 'video.mp4';
        if (res.ok) {
          _showToast('录屏已保存：videos\\$fileName');
        } else {
          _showToast('录屏已结束（${res.error}）');
        }
      } finally {
        _recordingBusy = false;
      }
    }
  }

  Future<void> _tickRecordingStatus() async {
    if (!mounted || !_isRecording) return;
    final st = await _bridge.getRecordingStatus();
    if (!mounted) return;
    if (!st.recording) {
      _recordingTimer?.cancel();
      _recordingTimer = null;
      setState(() {
        _isRecording = false;
        _recordingElapsedMs = 0;
      });
      await _syncTitlebarReserve();
      if (st.error.isNotEmpty) {
        _showToast('录屏已停止：${st.error}');
      }
      return;
    }
    setState(() {
      _recordingElapsedMs = st.elapsedMs;
      _recordDotBright = !_recordDotBright;
    });
  }

  String _formatRecordingDuration(int elapsedMs) {
    final totalSec = elapsedMs ~/ 1000;
    final hours = totalSec ~/ 3600;
    final mins = (totalSec % 3600) ~/ 60;
    final secs = totalSec % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    if (hours > 0) {
      return '${two(hours)}:${two(mins)}:${two(secs)}';
    }
    return '${two(mins)}:${two(secs)}';
  }

  Future<void> _openScreenshotsFolder() async {
    if (_envInfo.repoRoot.isEmpty) {
      _showToast('未定位到仓库目录');
      return;
    }
    final ok = await _bridge.openFolder('${_envInfo.repoRoot}\\pictures');
    if (!ok) _showToast('无法打开截图目录');
  }

  Future<void> _openVideosFolder() async {
    if (_envInfo.repoRoot.isEmpty) {
      _showToast('未定位到仓库目录');
      return;
    }
    final ok = await _bridge.openFolder('${_envInfo.repoRoot}\\videos');
    if (!ok) _showToast('无法打开录屏目录');
  }

  Future<void> _sendAndroidKey(int keyCode, String label) async {
    final ok = await AdbService.sendKeyEvent(
      _envInfo.adbExe,
      _activeConfig.adbPort,
      keyCode,
    );
    if (!ok) {
      _showToast('发送「$label」失败，请确认 ADB 已连接');
    }
  }

  Future<void> _takeScreenshot() async {
    if (_envInfo.repoRoot.isEmpty) {
      _showToast('未定位到保存目录');
      return;
    }
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final outputPath = '${_envInfo.repoRoot}\\pictures\\lae_$stamp.png';

    final res = await _bridge.saveShmScreenshot(
      instanceId: _activeConfig.instanceId,
      outputPath: outputPath,
    );
    if (res.ok) {
      _showToast('已保存截图：pictures\\lae_$stamp.png');
      return;
    }
    final fallbackOk = await AdbService.fallbackScreenshot(
      _envInfo.adbExe,
      _activeConfig.adbPort,
      outputPath,
    );
    if (fallbackOk) {
      _showToast('已通过 ADB 保存截图：pictures\\lae_$stamp.png');
    } else {
      _showToast('截图失败（${res.error}）');
    }
  }

  Future<void> _pickAndInstallApk() async {
    final path = await _bridge.pickApkFile();
    if (path != null && path.isNotEmpty) {
      await _installApks([path]);
    }
  }

  void _handleApkFilesDropped(List<String> paths) {
    unawaited(_installApks(paths));
  }

  Future<void> _installApks(List<String> paths) async {
    for (final path in paths) {
      final name = path.split(RegExp(r'[\\/]')).last;
      _showToast('正在安装 $name...');
      final (ok, msg) = await AdbService.installApk(
        _envInfo.adbExe,
        _activeConfig.adbPort,
        path,
      );
      _showToast(ok ? '已安装：$name' : '安装失败（$name）：$msg');
    }
  }

  void _requestRestart() {
    if (_keymapEditorOpen) {
      unawaited(_bridge.stopShmTexture());
      _editorFallbackImage?.dispose();
      _editorFallbackImage = null;
    }
    setState(() {
      _settingsOpen = false;
      _keymapEditorOpen = false;
      _liveTextureId = null;
    });
    _settingsBackdrop?.dispose();
    _settingsBackdrop = null;
    unawaited(_syncHudOverlay());
    if (_vmState == VmState.running || _vmState == VmState.booting) {
      unawaited(_bridge.shutdownVm(restart: true));
    } else {
      _autoRetryCount = 0;
      unawaited(_launchVm());
    }
  }

  void _requestShutdownExit() {
    unawaited(_bridge.windowRequestClose());
  }

  Future<void> _openPowerMenu() async {
    final box = _powerBtnKey.currentContext?.findRenderObject() as RenderBox?;
    final anchor = (box != null && box.hasSize)
        ? box.localToGlobal(Offset(0, box.size.height))
        : const Offset(1280, 260);
    final choice = await _bridge.showPowerMenu(anchor);
    if (!mounted) return;
    if (choice == 'restart') {
      _requestRestart();
    } else if (choice == 'shutdown') {
      _requestShutdownExit();
    }
  }

  void _showRailTooltip(String text, Rect rect) {
    unawaited(_bridge.showTooltip(text: text, anchorRect: rect, placement: 'left'));
  }

  void _showCaptionTooltip(String text, Rect rect) {
    unawaited(_bridge.showTooltip(text: text, anchorRect: rect, placement: 'below'));
  }

  void _hideNativeTooltip() {
    unawaited(_bridge.hideTooltip());
  }

  void _showToast(String message) {
    _toastTimer?.cancel();
    if (!mounted) return;
    setState(() => _toastMessage = message);
    _toastTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _toastMessage = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = _palette;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_settingsOpen) {
            unawaited(_closeSettings());
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: p.chrome,
          body: Stack(
            children: [
              Column(
                children: [
                  _buildTitleBar(p),
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(child: _buildViewportArea(p)),
                        if (!_config.railCollapsed) _buildRightRail(p),
                      ],
                    ),
                  ),
                ],
              ),

              // Independent Win11 Settings Dialog Window (centered modal)
              if (_settingsOpen)
                Positioned.fill(
                  child: GestureDetector(
                    onTap: () => unawaited(_closeSettings()),
                    child: Container(
                      color: p.dimBackdrop,
                      alignment: Alignment.center,
                      child: GestureDetector(
                        onTap: () {},
                        child: SettingsDialog(
                          palette: p,
                          config: _config,
                          activeConfig: _activeConfig,
                          envInfo: _envInfo,
                          shmInfo: _shmInfo,
                          pipeReachable: _pipeReachable,
                          pipeRttMs: _pipeRttMs,
                          gamepadConnected: _gamepadConnected,
                          onConfigChanged: (next) =>
                              unawaited(_updateConfig(next)),
                          onKeymapToggled: (v) => unawaited(_toggleKeymap(v)),
                          onOpenKeymapEditor: () =>
                              unawaited(_openKeymapEditor()),
                          onOpenScreenshotsFolder: () =>
                              unawaited(_openScreenshotsFolder()),
                          onOpenVideosFolder: () =>
                              unawaited(_openVideosFolder()),
                          onRequestRestart: _requestRestart,
                          onClose: () => unawaited(_closeSettings()),
                          onNotify: _showToast,
                        ),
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

  Widget _buildTitleBar(Win11Palette p) {
    return Container(
      height: _titlebarH,
      decoration: BoxDecoration(
        color: p.chrome,
        border: Border(bottom: BorderSide(color: p.divider)),
      ),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => unawaited(_bridge.windowStartDrag()),
              onDoubleTap: () => unawaited(_bridge.windowToggleMaximize()),
              child: SizedBox(
                height: _titlebarH,
                child: Row(
                  children: [
                    const SizedBox(width: 12),
                    // 14px monochrome geometric app icon
                    CustomPaint(
                      size: const Size(14, 14),
                      painter: _AppIconPainter(
                        p.textPrimary.withValues(alpha: 0.85),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Oh-My-ArknightsEmu — ${_config.profile.displayName}',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: p.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_toastMessage != null)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: p.chromeHover,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: p.outerBorder),
                  ),
                  child: Text(
                    _toastMessage!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ),
              ),
            ),
          if (_isRecording)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => unawaited(_toggleRecording()),
                  child: Container(
                    height: 22,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: p.danger.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: p.danger.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AnimatedOpacity(
                          duration: const Duration(milliseconds: 350),
                          opacity: _recordDotBright ? 1.0 : 0.35,
                          child: Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: p.danger,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _formatRecordingDuration(_recordingElapsedMs),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontFamily: 'Consolas',
                            color: p.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_config.railCollapsed)
            Win11CaptionButton(
              palette: p,
              tooltip: '展开工具栏',
              width: 40,
              onTap: () => unawaited(_toggleRail()),
              onShowTooltip: _showCaptionTooltip,
              onHideTooltip: _hideNativeTooltip,
              iconBuilder: (c) => Icon(
                Icons.view_sidebar_outlined,
                size: 15,
                color: p.textSecondary,
              ),
            ),
          Win11CaptionButton(
            palette: p,
            tooltip: '最小化',
            onTap: () => unawaited(_bridge.windowMinimize()),
            onShowTooltip: _showCaptionTooltip,
            onHideTooltip: _hideNativeTooltip,
            iconBuilder: (c) => CaptionIconMinimize(color: c),
          ),
          Win11CaptionButton(
            palette: p,
            tooltip: _isMaximized ? '还原' : '最大化',
            onTap: () => unawaited(_bridge.windowToggleMaximize()),
            onShowTooltip: _showCaptionTooltip,
            onHideTooltip: _hideNativeTooltip,
            iconBuilder: (c) =>
                CaptionIconMaximize(color: c, isMaximized: _isMaximized),
          ),
          Win11CaptionButton(
            palette: p,
            tooltip: '关闭',
            isClose: true,
            onTap: () => unawaited(_bridge.windowRequestClose()),
            onShowTooltip: _showCaptionTooltip,
            onHideTooltip: _hideNativeTooltip,
            iconBuilder: (c) => CaptionIconClose(color: c),
          ),
        ],
      ),
    );
  }

  Widget _buildViewportArea(Win11Palette p) {
    if (_keymapEditorOpen) {
      return KeymapEditorOverlay(
        palette: p,
        initialProfile: _keymapProfile,
        profileFiles: _profileFiles,
        activeProfilePath: _activeProfilePath,
        liveTextureId: _liveTextureId,
        fallbackImage: _editorFallbackImage,
        hudVisible: _config.hudVisible,
        hudOpacity: _config.hudOpacity,
        onHudConfigChanged: (visible, opacity) {
          unawaited(
            _updateConfig(
              _config.copyWith(hudVisible: visible, hudOpacity: opacity),
            ),
          );
        },
        onSelectProfileFile: (path) => unawaited(_handleSelectProfileFile(path)),
        onSave: (profile, newFileName) =>
            unawaited(_handleKeymapEditorSave(profile, newFileName)),
        onCancel: () => unawaited(_closeKeymapEditor()),
      );
    }

    if (_settingsOpen && _settingsBackdrop != null) {
      return Container(
        color: const Color(0xFF000000),
        alignment: Alignment.center,
        child: RawImage(
          image: _settingsBackdrop,
          fit: BoxFit.contain,
          width: double.infinity,
          height: double.infinity,
        ),
      );
    }

    switch (_vmState) {
      case VmState.running:
        return Container(color: const Color(0xFF000000));
      case VmState.initializing:
      case VmState.booting:
      case VmState.shuttingDown:
        return Container(
          color: p.surfaceBg,
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: p.accent,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _bootStatus,
                style: TextStyle(fontSize: 13, color: p.textPrimary),
              ),
              const SizedBox(height: 6),
              Text(
                '${_activeConfig.profile.displayName} · ${_activeConfig.cpus} ${_activeConfig.pinPhysicalCores ? '物理核' : '核'} · ${_activeConfig.memMb ~/ 1024} GB · ${_activeConfig.resolutionLabel}',
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'Consolas',
                  color: p.textSecondary,
                ),
              ),
              if (_vmState == VmState.shuttingDown) ...[
                const SizedBox(height: 18),
                Win11Button(
                  palette: p,
                  label: '强制关闭',
                  onTap: () =>
                      unawaited(_bridge.shutdownVm(restart: false, force: true)),
                ),
              ],
            ],
          ),
        );
      case VmState.error:
        return Container(
          color: p.surfaceBg,
          alignment: Alignment.center,
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 28, color: p.danger),
              const SizedBox(height: 12),
              Text(
                _errorMessage,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: p.textPrimary),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Win11Button(
                    palette: p,
                    label: '重试启动',
                    accent: true,
                    onTap: () {
                      _autoRetryCount = 0;
                      unawaited(_launchVm());
                    },
                  ),
                  const SizedBox(width: 10),
                  Win11Button(
                    palette: p,
                    label: '设置',
                    onTap: () => unawaited(_openSettings()),
                  ),
                ],
              ),
            ],
          ),
        );
    }
  }

  Widget _buildRightRail(Win11Palette p) {
    return Container(
      width: _railW,
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: p.chrome,
        border: Border(left: BorderSide(color: p.divider)),
      ),
      child: Column(
        children: [
          Win11RailButton(
            palette: p,
            tooltip: '截图',
            icon: Icons.camera_alt_outlined,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_takeScreenshot()),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: _isRecording ? '停止录屏' : '录屏',
            icon: _isRecording
                ? Icons.stop_circle_outlined
                : Icons.radio_button_checked,
            isActive: _isRecording,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_toggleRecording()),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: _config.keymapEnabled ? '暂停按键映射 (F1)' : '开启按键映射 (F1)',
            icon: Icons.keyboard_outlined,
            isActive: _config.keymapEnabled,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_toggleKeymap(!_config.keymapEnabled)),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: '编辑键位',
            icon: Icons.tune_outlined,
            isActive: _keymapEditorOpen,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () {
              if (_keymapEditorOpen) {
                unawaited(_closeKeymapEditor());
              } else {
                unawaited(_openKeymapEditor());
              }
            },
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: '安装 APK',
            icon: Icons.download_outlined,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_pickAndInstallApk()),
          ),
          Container(
            width: 20,
            height: 1,
            margin: const EdgeInsets.symmetric(vertical: 8),
            color: p.divider,
          ),
          Win11RailButton(
            palette: p,
            tooltip: '收起侧栏',
            icon: Icons.keyboard_double_arrow_left,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_toggleRail()),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: '设置',
            icon: Icons.settings_outlined,
            isActive: _settingsOpen,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_openSettings()),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            key: _powerBtnKey,
            palette: p,
            tooltip: '电源',
            icon: Icons.power_settings_new,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_openPowerMenu()),
          ),
          const Spacer(),
          Win11RailButton(
            palette: p,
            tooltip: '多任务',
            icon: Icons.crop_square_rounded,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_sendAndroidKey(187, '多任务')),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: '主页',
            icon: Icons.circle_outlined,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_sendAndroidKey(3, '主页')),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: '返回',
            icon: Icons.chevron_left,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_sendAndroidKey(4, '返回')),
          ),
        ],
      ),
    );
  }
}

class _AppIconPainter extends CustomPainter {
  _AppIconPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(1.0, 1.0, 12.0, 12.0),
        const Radius.circular(2.2),
      ),
      stroke,
    );
    final fill = Paint()..color = color;
    final tri = Path()
      ..moveTo(5.3, 4.4)
      ..lineTo(9.8, 7.0)
      ..lineTo(5.3, 9.6)
      ..close();
    canvas.drawPath(tri, fill);
  }

  @override
  bool shouldRepaint(_AppIconPainter oldDelegate) => oldDelegate.color != color;
}
