import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'models/emulator_config.dart';
import 'services/lae_bridge.dart';
import 'theme/win11_theme.dart';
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
  int _autoRetryCount = 0;

  ui.Image? _settingsBackdrop;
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
    _settingsBackdrop?.dispose();
    _bridge.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    try {
      final env = await _bridge.getEnvironmentInfo();
      final loaded = await EmulatorConfig.loadFromDisk(env.repoRoot);
      final zoomed = await _bridge.isWindowMaximized();
      if (!mounted) return;
      setState(() {
        _envInfo = env;
        _config = loaded;
        _activeConfig = loaded;
        _isMaximized = zoomed;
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
    // 3 * 46px caption buttons = 138px; add 40px when rail expand button is shown.
    final reserve = _config.railCollapsed ? 178.0 : 138.0;
    await _bridge.setTitlebarReserve(reserve);
  }

  Future<void> _launchVm() async {
    if (_envInfo.repoRoot.isEmpty) {
      setState(() {
        _vmState = VmState.error;
        _errorMessage = '未找到仓库根目录（scripts\\launch\\common.ps1）。';
      });
      return;
    }
    if (!_envInfo.hasCrosvm) {
      setState(() {
        _vmState = VmState.error;
        _errorMessage = '未找到 crosvm.exe，请先完成构建。';
      });
      return;
    }
    if (!_envInfo.hasProfileImage(_config.profileId)) {
      setState(() {
        _vmState = VmState.error;
        _errorMessage =
            '未找到镜像 ${_config.profile.displayName} 的磁盘文件，请在设置中切换已安装的镜像。';
      });
      return;
    }

    _pollTimer?.cancel();
    _retryTimer?.cancel();
    _surfaceReadyAt = null;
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

    setState(() {
      _pipeReachable = reply.ok;
      _pipeRttMs = reply.rttMs;
      _shmInfo = shm;
    });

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
          if (!_settingsOpen) {
            await _bridge.setViewportState(
              titlebarH: _titlebarH,
              railW: _currentRailW,
              showVm: true,
            );
          }
          // Keep polling slower while running for live MAA status inside Settings.
          _pollTimer?.cancel();
          _pollTimer = Timer.periodic(
            const Duration(seconds: 3),
            (_) => unawaited(_pollVmStatus()),
          );
        } else {
          setState(() => _bootStatus = '正在等待 Android 首帧...');
        }
      }
    }
  }

  void _handleShuttingDown(bool restart) {
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _settingsOpen = false;
      _vmState = VmState.shuttingDown;
      _bootStatus = restart ? '正在重启，等待 Android 安全退出...' : '正在安全关机，等待 Android 退出...';
    });
  }

  void _handleVmExited(int exitCode, bool wasRestart) {
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    if (!mounted) return;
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
    setState(() => _config = next);
    await next.saveToDisk(_envInfo.repoRoot);
    if (themeChanged) {
      await _bridge.applyTheme(next.darkMode);
    }
  }

  Future<void> _toggleRail() async {
    final next = _config.copyWith(railCollapsed: !_config.railCollapsed);
    setState(() => _config = next);
    await next.saveToDisk(_envInfo.repoRoot);
    await _syncTitlebarReserve();
    if (_vmState == VmState.running && !_settingsOpen) {
      await _bridge.setViewportState(
        titlebarH: _titlebarH,
        railW: _currentRailW,
        showVm: true,
      );
    }
  }

  Future<void> _openSettings() async {
    if (_settingsOpen) return;
    unawaited(_bridge.hideTooltip());

    ui.Image? snapshotImage;
    if (_vmState == VmState.running) {
      final snap = await _bridge.captureShmSnapshot(_activeConfig.instanceId);
      if (snap != null) {
        snapshotImage = await _decodeRgba(snap.rgba, snap.width, snap.height);
      }
    }

    if (!mounted) {
      snapshotImage?.dispose();
      return;
    }

    _settingsBackdrop?.dispose();
    setState(() {
      _settingsBackdrop = snapshotImage;
      _settingsOpen = true;
    });

    await _bridge.setViewportState(
      titlebarH: _titlebarH,
      railW: _currentRailW,
      showVm: false,
    );
    unawaited(_pollVmStatus());
  }

  Future<void> _closeSettings() async {
    if (!_settingsOpen) return;
    setState(() {
      _settingsOpen = false;
    });
    _settingsBackdrop?.dispose();
    _settingsBackdrop = null;

    if (_vmState == VmState.running) {
      await _bridge.setViewportState(
        titlebarH: _titlebarH,
        railW: _currentRailW,
        showVm: true,
      );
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
    _showToast(enabled ? '按键映射已开启' : '按键映射已暂停');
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
    setState(() {
      _settingsOpen = false;
    });
    _settingsBackdrop?.dispose();
    _settingsBackdrop = null;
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
                          onConfigChanged: (next) =>
                              unawaited(_updateConfig(next)),
                          onKeymapToggled: (v) => unawaited(_toggleKeymap(v)),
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
            tooltip: '录屏（M5.5 接入）',
            icon: Icons.radio_button_checked,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => _showToast('硬件录屏将在 M5.5 接入（Win11 WGC）'),
          ),
          const SizedBox(height: 4),
          Win11RailButton(
            palette: p,
            tooltip: '按键映射开关',
            icon: Icons.keyboard_outlined,
            isActive: _config.keymapEnabled,
            onShowTooltip: _showRailTooltip,
            onHideTooltip: _hideNativeTooltip,
            onTap: () => unawaited(_toggleKeymap(!_config.keymapEnabled)),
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
