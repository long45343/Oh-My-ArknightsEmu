import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/emulator_config.dart';
import '../services/lae_bridge.dart';
import '../theme/win11_theme.dart';
import 'win11_controls.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({
    super.key,
    required this.palette,
    required this.config,
    required this.activeConfig,
    required this.envInfo,
    required this.shmInfo,
    required this.pipeReachable,
    required this.pipeRttMs,
    required this.onConfigChanged,
    required this.onKeymapToggled,
    required this.onRequestRestart,
    required this.onClose,
    required this.onNotify,
  });

  final Win11Palette palette;
  final EmulatorConfig config;
  final EmulatorConfig activeConfig;
  final EnvironmentInfo envInfo;
  final ShmInfo shmInfo;
  final bool pipeReachable;
  final double pipeRttMs;
  final ValueChanged<EmulatorConfig> onConfigChanged;
  final ValueChanged<bool> onKeymapToggled;
  final VoidCallback onRequestRestart;
  final VoidCallback onClose;
  final ValueChanged<String> onNotify;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

enum _SettingsTab { system, perf, maa, input }

class _SettingsDialogState extends State<SettingsDialog> {
  _SettingsTab _tab = _SettingsTab.system;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final needsRestart = widget.config.requiresRestart(widget.activeConfig);

    return Container(
      width: 640,
      height: 430,
      constraints: const BoxConstraints(maxWidth: 640, maxHeight: 430),
      decoration: BoxDecoration(
        color: p.dialogBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.outerBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0xA6000000),
            blurRadius: 64,
            offset: Offset(0, 24),
          ),
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // 32px Dialog Titlebar
          Container(
            height: 32,
            decoration: BoxDecoration(
              color: p.chrome,
              border: Border(bottom: BorderSide(color: p.divider)),
            ),
            child: Row(
              children: [
                const SizedBox(width: 12),
                Text(
                  '设置',
                  style: TextStyle(fontSize: 12, color: p.textPrimary),
                ),
                const Spacer(),
                Win11CaptionButton(
                  palette: p,
                  tooltip: '关闭设置窗口',
                  isClose: true,
                  onTap: widget.onClose,
                  iconBuilder: (c) => CaptionIconClose(color: c),
                ),
              ],
            ),
          ),

          // Body: Left NavigationView (156px) + Right Content Pane
          Expanded(
            child: Row(
              children: [
                Container(
                  width: 156,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: p.dialogNav,
                    border: Border(right: BorderSide(color: p.divider)),
                  ),
                  child: Column(
                    children: [
                      _NavTabItem(
                        palette: p,
                        icon: Icons.desktop_windows_outlined,
                        label: '系统与实例',
                        selected: _tab == _SettingsTab.system,
                        onTap: () => setState(() => _tab = _SettingsTab.system),
                      ),
                      const SizedBox(height: 4),
                      _NavTabItem(
                        palette: p,
                        icon: Icons.memory_outlined,
                        label: '性能与显示',
                        selected: _tab == _SettingsTab.perf,
                        onTap: () => setState(() => _tab = _SettingsTab.perf),
                      ),
                      const SizedBox(height: 4),
                      _NavTabItem(
                        palette: p,
                        icon: Icons.link_outlined,
                        label: 'MAA 联动',
                        selected: _tab == _SettingsTab.maa,
                        onTap: () => setState(() => _tab = _SettingsTab.maa),
                      ),
                      const SizedBox(height: 4),
                      _NavTabItem(
                        palette: p,
                        icon: Icons.keyboard_outlined,
                        label: '按键与录屏',
                        selected: _tab == _SettingsTab.input,
                        onTap: () => setState(() => _tab = _SettingsTab.input),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: _buildTabContent(p),
                  ),
                ),
              ],
            ),
          ),

          // Restart hint bar when VM launch-time params changed
          if (needsRestart)
            Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: p.cardBg,
                border: Border(top: BorderSide(color: p.divider)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 15, color: p.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '硬件或镜像配置已变更，重启模拟器后生效',
                      style: TextStyle(fontSize: 12, color: p.textPrimary),
                    ),
                  ),
                  Win11Button(
                    palette: p,
                    label: '立即重启',
                    accent: true,
                    onTap: widget.onRequestRestart,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTabContent(Win11Palette p) {
    switch (_tab) {
      case _SettingsTab.system:
        return _buildSystemTab(p);
      case _SettingsTab.perf:
        return _buildPerfTab(p);
      case _SettingsTab.maa:
        return _buildMaaTab(p);
      case _SettingsTab.input:
        return _buildInputTab(p);
    }
  }

  Widget _sectionTitle(Win11Palette p, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: p.textPrimary,
        ),
      ),
    );
  }

  Widget _buildSystemTab(Win11Palette p) {
    final cfg = widget.config;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(p, '系统与实例'),
        Win11SettingsCard(
          palette: p,
          title: '系统镜像',
          subtitle: '切换后将在下次重启模拟器时生效',
          trailing: Win11Dropdown<String>(
            palette: p,
            value: cfg.profileId,
            options: VmProfile.all.map((prof) {
              final exists = widget.envInfo.hasProfileImage(prof.id);
              final label =
                  exists ? prof.displayName : '${prof.displayName}（未安装）';
              return Win11DropdownOption<String>(
                value: prof.id,
                label: label,
              );
            }).toList(),
            onChanged: (id) {
              widget.onConfigChanged(cfg.copyWith(profileId: id));
            },
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '外观主题',
          subtitle: '切换深色云母或浅色云母边框（实时生效）',
          trailing: Win11Dropdown<bool>(
            palette: p,
            value: cfg.darkMode,
            options: const [
              Win11DropdownOption<bool>(value: true, label: '深色云母'),
              Win11DropdownOption<bool>(value: false, label: '浅色云母'),
            ],
            onChanged: (dark) {
              widget.onConfigChanged(cfg.copyWith(darkMode: dark));
            },
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '运行架构',
          subtitle: 'WHPX + crosvm + gfxstream (ANGLE Vulkan) + DigitalisX64。采用原生子窗口嵌入，游玩态无额外显存拷贝。',
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '多开预留',
          subtitle: '底层端口、命名管道与共享内存已按实例编号隔离，当前 UI 专注单窗体',
          trailing: Text(
            'ID #${cfg.instanceId}',
            style: TextStyle(
              fontSize: 12,
              fontFamily: 'Consolas',
              color: p.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPerfTab(Win11Palette p) {
    final cfg = widget.config;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(p, '性能与显示'),
        Win11SettingsCard(
          palette: p,
          title: 'CPU 核心数',
          subtitle: '分配给虚拟机的虚拟核心数量',
          trailing: Win11Dropdown<int>(
            palette: p,
            value: cfg.cpus,
            options: const [
              Win11DropdownOption<int>(value: 4, label: '4 核（推荐）'),
              Win11DropdownOption<int>(value: 6, label: '6 核'),
              Win11DropdownOption<int>(value: 8, label: '8 核'),
            ],
            onChanged: (v) => widget.onConfigChanged(cfg.copyWith(cpus: v)),
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '物理核绑核',
          subtitle: '跳过超线程逻辑核，降低帧时间抖动（--no-smt）',
          trailing: Win11ToggleSwitch(
            palette: p,
            value: cfg.pinPhysicalCores,
            onChanged: (v) =>
                widget.onConfigChanged(cfg.copyWith(pinPhysicalCores: v)),
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '内存大小',
          subtitle: '虚拟机可用物理内存上限',
          trailing: Win11Dropdown<int>(
            palette: p,
            value: cfg.memMb,
            options: const [
              Win11DropdownOption<int>(value: 6144, label: '6 GB'),
              Win11DropdownOption<int>(value: 8192, label: '8 GB（推荐）'),
              Win11DropdownOption<int>(value: 12288, label: '12 GB'),
            ],
            onChanged: (v) => widget.onConfigChanged(cfg.copyWith(memMb: v)),
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '显示分辨率',
          subtitle: 'Android 逻辑画面分辨率',
          trailing: Win11Dropdown<String>(
            palette: p,
            value: '${cfg.displayW}x${cfg.displayH}',
            options: const [
              Win11DropdownOption<String>(value: '1600x900', label: '1600×900'),
              Win11DropdownOption<String>(value: '1920x1080', label: '1920×1080'),
              Win11DropdownOption<String>(value: '1280x720', label: '1280×720'),
            ],
            onChanged: (res) {
              final parts = res.split('x');
              final w = int.parse(parts[0]);
              final h = int.parse(parts[1]);
              widget.onConfigChanged(cfg.copyWith(displayW: w, displayH: h));
            },
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '刷新率上限',
          subtitle: '匹配主机显示器刷新率',
          trailing: Win11Dropdown<int>(
            palette: p,
            value: cfg.displayR,
            options: const [
              Win11DropdownOption<int>(value: 60, label: '60 Hz'),
              Win11DropdownOption<int>(value: 120, label: '120 Hz'),
            ],
            onChanged: (v) => widget.onConfigChanged(cfg.copyWith(displayR: v)),
          ),
        ),
      ],
    );
  }

  Widget _buildMaaTab(Win11Palette p) {
    final env = widget.envInfo;
    final shmReady = env.hasIpcDll && widget.shmInfo.available;
    final pipeReady = env.hasMuMuManager && widget.pipeReachable;
    final rttLabel = widget.pipeReachable
        ? '就绪 · ${widget.pipeRttMs.toStringAsFixed(1)} ms'
        : (env.hasMuMuManager ? '等待启动' : '缺失组件');
    final shmLabel = shmReady
        ? '就绪 · ${widget.shmInfo.width}×${widget.shmInfo.height}'
        : (env.hasIpcDll ? '等待首帧' : '缺失组件');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(p, 'MAA 联动'),
        Win11SettingsCard(
          palette: p,
          title: '截图增强 (SHM)',
          subtitle: '共享内存双缓冲按需导出，最小化时仍可截取',
          trailing: Text(
            shmLabel,
            style: TextStyle(
              fontSize: 12,
              fontFamily: 'Consolas',
              color: shmReady ? p.success : p.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '触控增强 (Pipe)',
          subtitle: '命名管道直连注入，兼容 MuMu12 协议',
          trailing: Text(
            rttLabel,
            style: TextStyle(
              fontSize: 12,
              fontFamily: 'Consolas',
              color: pipeReady ? p.success : p.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: 'ADB 连接地址',
          subtitle: 'MAA 端填入此地址以绑定当前实例',
          trailing: Text(
            '127.0.0.1:${widget.config.adbPort}',
            style: TextStyle(
              fontSize: 12,
              fontFamily: 'Consolas',
              color: p.textPrimary,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: 'MuMu12 兼容路径',
          subtitle: env.mumuCompatPath.isEmpty ? '未定位到仓库目录' : env.mumuCompatPath,
          trailing: Win11Button(
            palette: p,
            label: '复制路径',
            onTap: () {
              if (env.mumuCompatPath.isNotEmpty) {
                Clipboard.setData(ClipboardData(text: env.mumuCompatPath));
                widget.onNotify('已复制 MuMu12 兼容路径到剪贴板');
              } else {
                widget.onNotify('未找到兼容路径');
              }
            },
          ),
        ),
      ],
    );
  }

  Widget _buildInputTab(Win11Palette p) {
    final cfg = widget.config;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(p, '按键与录屏'),
        Win11SettingsCard(
          palette: p,
          title: '按键映射',
          subtitle: '启用键盘/手柄到虚拟多点触控的映射',
          trailing: Win11ToggleSwitch(
            palette: p,
            value: cfg.keymapEnabled,
            onChanged: widget.onKeymapToggled,
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '默认键位方案',
          subtitle: '可视化拖拽改键将在 M5.5 阶段接入',
          trailing: Text(
            'arknights.json',
            style: TextStyle(
              fontSize: 12,
              fontFamily: 'Consolas',
              color: p.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Win11SettingsCard(
          palette: p,
          title: '截图与录屏保存目录',
          subtitle: '截图：pictures\\  ·  录屏：videos\\\n录屏采用 Win11 WGC + Media Foundation 硬件编码器（M5.5 实现）。',
        ),
      ],
    );
  }
}

class _NavTabItem extends StatefulWidget {
  const _NavTabItem({
    required this.palette,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Win11Palette palette;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_NavTabItem> createState() => _NavTabItemState();
}

class _NavTabItemState extends State<_NavTabItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final bg = (widget.selected || _hover)
        ? p.chromeHover
        : const Color(0x00000000);
    final fg = (widget.selected || _hover) ? p.textPrimary : p.textSecondary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              if (widget.selected)
                Positioned(
                  left: -10,
                  child: Container(
                    width: 3,
                    height: 16,
                    decoration: BoxDecoration(
                      color: p.accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Row(
                children: [
                  Icon(widget.icon, size: 16, color: fg),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: widget.selected
                            ? FontWeight.w500
                            : FontWeight.w400,
                        color: fg,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
