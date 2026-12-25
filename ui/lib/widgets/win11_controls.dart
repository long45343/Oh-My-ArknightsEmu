import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/win11_theme.dart';

typedef TooltipShowCallback = void Function(String text, Rect anchorRect);

class Win11CaptionButton extends StatefulWidget {
  const Win11CaptionButton({
    super.key,
    required this.palette,
    required this.tooltip,
    required this.onTap,
    required this.iconBuilder,
    this.isClose = false,
    this.width = 46,
    this.height = 32,
    this.onShowTooltip,
    this.onHideTooltip,
  });

  final Win11Palette palette;
  final String tooltip;
  final VoidCallback onTap;
  final Widget Function(Color color) iconBuilder;
  final bool isClose;
  final double width;
  final double height;
  final TooltipShowCallback? onShowTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<Win11CaptionButton> createState() => _Win11CaptionButtonState();
}

class _Win11CaptionButtonState extends State<Win11CaptionButton> {
  bool _hover = false;
  bool _down = false;
  Timer? _tipTimer;

  @override
  void dispose() {
    _tipTimer?.cancel();
    super.dispose();
  }

  void _scheduleTooltip() {
    _tipTimer?.cancel();
    if (widget.onShowTooltip == null || widget.tooltip.isEmpty) return;
    _tipTimer = Timer(const Duration(milliseconds: 420), () {
      if (!mounted || !_hover) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      widget.onShowTooltip?.call(widget.tooltip, rect);
    });
  }

  void _hideTooltip() {
    _tipTimer?.cancel();
    widget.onHideTooltip?.call();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    Color bg = const Color(0x00000000);
    Color fg = p.textPrimary;
    if (_hover) {
      if (widget.isClose) {
        bg = _down ? p.danger.withValues(alpha: 0.85) : p.danger;
        fg = const Color(0xFFFFFFFF);
      } else {
        bg = _down ? p.chromeActive : p.chromeHover;
      }
    }

    return MouseRegion(
      onEnter: (_) {
        setState(() => _hover = true);
        _scheduleTooltip();
      },
      onExit: (_) {
        setState(() {
          _hover = false;
          _down = false;
        });
        _hideTooltip();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) {
          _hideTooltip();
          setState(() => _down = true);
        },
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        onTap: widget.onTap,
        child: Container(
          width: widget.width,
          height: widget.height,
          color: bg,
          alignment: Alignment.center,
          child: widget.iconBuilder(fg),
        ),
      ),
    );
  }
}

class Win11RailButton extends StatefulWidget {
  const Win11RailButton({
    super.key,
    required this.palette,
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.isActive = false,
    this.onShowTooltip,
    this.onHideTooltip,
  });

  final Win11Palette palette;
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final bool isActive;
  final TooltipShowCallback? onShowTooltip;
  final VoidCallback? onHideTooltip;

  @override
  State<Win11RailButton> createState() => _Win11RailButtonState();
}

class _Win11RailButtonState extends State<Win11RailButton> {
  bool _hover = false;
  bool _down = false;
  Timer? _tipTimer;

  @override
  void dispose() {
    _tipTimer?.cancel();
    super.dispose();
  }

  void _scheduleTooltip() {
    _tipTimer?.cancel();
    if (widget.onShowTooltip == null || widget.tooltip.isEmpty) return;
    _tipTimer = Timer(const Duration(milliseconds: 280), () {
      if (!mounted || !_hover) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      widget.onShowTooltip?.call(widget.tooltip, rect);
    });
  }

  void _hideTooltip() {
    _tipTimer?.cancel();
    widget.onHideTooltip?.call();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    Color bg = const Color(0x00000000);
    if (_down) {
      bg = p.chromeActive;
    } else if (_hover || widget.isActive) {
      bg = p.chromeHover;
    }
    final fg = (widget.isActive || _hover) ? p.textPrimary : p.textSecondary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hover = true);
        _scheduleTooltip();
      },
      onExit: (_) {
        setState(() {
          _hover = false;
          _down = false;
        });
        _hideTooltip();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) {
          _hideTooltip();
          setState(() => _down = true);
        },
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        onTap: widget.onTap,
        child: Container(
          width: 36,
          height: 32,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (widget.isActive)
                Positioned(
                  left: 0,
                  child: Container(
                    width: 3,
                    height: 16,
                    decoration: BoxDecoration(
                      color: p.accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Icon(widget.icon, size: 17, color: fg),
            ],
          ),
        ),
      ),
    );
  }
}

class Win11ToggleSwitch extends StatelessWidget {
  const Win11ToggleSwitch({
    super.key,
    required this.palette,
    required this.value,
    required this.onChanged,
  });

  final Win11Palette palette;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => onChanged(!value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 40,
          height: 20,
          decoration: BoxDecoration(
            color: value ? p.accent : const Color(0x00000000),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: value ? p.accent : p.toggleOff,
              width: 1,
            ),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 140),
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: value ? p.accentText : p.toggleKnob,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Win11SettingsCard extends StatelessWidget {
  const Win11SettingsCard({
    super.key,
    required this.palette,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final Win11Palette palette;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: p.cardBg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: p.cardBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: p.textPrimary,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    style: TextStyle(
                      fontSize: 12,
                      color: p.textSecondary,
                      height: 1.35,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 16),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class Win11DropdownOption<T> {
  const Win11DropdownOption({required this.value, required this.label});

  final T value;
  final String label;
}

class Win11Dropdown<T> extends StatefulWidget {
  const Win11Dropdown({
    super.key,
    required this.palette,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final Win11Palette palette;
  final T value;
  final List<Win11DropdownOption<T>> options;
  final ValueChanged<T> onChanged;

  @override
  State<Win11Dropdown<T>> createState() => _Win11DropdownState<T>();
}

class _Win11DropdownState<T> extends State<Win11Dropdown<T>> {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  bool _hover = false;

  @override
  void dispose() {
    _removeOverlay();
    super.dispose();
  }

  void _removeOverlay() {
    _entry?.remove();
    _entry = null;
  }

  void _toggleMenu() {
    if (_entry != null) {
      _removeOverlay();
      return;
    }
    final overlay = Overlay.of(context);
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;

    final triggerSize = box.size;
    final triggerPos = box.localToGlobal(Offset.zero);
    final screenH = MediaQuery.of(context).size.height;
    final menuW = triggerSize.width < 128 ? 128.0 : triggerSize.width;
    final menuH = widget.options.length * 32.0 + 8.0;
    final openUp = (triggerPos.dy + triggerSize.height + 4 + menuH) > (screenH - 16);
    final p = widget.palette;

    _entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _removeOverlay,
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: openUp ? Alignment.topRight : Alignment.bottomRight,
            followerAnchor: openUp ? Alignment.bottomRight : Alignment.topRight,
            offset: Offset(0, openUp ? -4 : 4),
            child: Material(
              color: const Color(0x00000000),
              child: Container(
                width: menuW,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: p.cardBg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: p.outerBorder),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x38000000),
                      blurRadius: 16,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: widget.options.map((opt) {
                    return _Win11ComboOptionRow<T>(
                      palette: p,
                      label: opt.label,
                      selected: opt.value == widget.value,
                      onTap: () {
                        _removeOverlay();
                        if (opt.value != widget.value) {
                          widget.onChanged(opt.value);
                        }
                      },
                    );
                  }).toList(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(_entry!);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    String currentLabel = '';
    for (final opt in widget.options) {
      if (opt.value == widget.value) {
        currentLabel = opt.label;
        break;
      }
    }

    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleMenu,
          child: Container(
            height: 30,
            constraints: const BoxConstraints(minWidth: 112),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: _hover ? p.cardHover : p.ctrlBg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: p.ctrlBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  currentLabel,
                  style: TextStyle(fontSize: 12, color: p.textPrimary),
                ),
                const SizedBox(width: 10),
                Icon(
                  Icons.keyboard_arrow_down,
                  size: 14,
                  color: p.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Win11ComboOptionRow<T> extends StatefulWidget {
  const _Win11ComboOptionRow({
    required this.palette,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Win11Palette palette;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_Win11ComboOptionRow<T>> createState() => _Win11ComboOptionRowState<T>();
}

class _Win11ComboOptionRowState<T> extends State<_Win11ComboOptionRow<T>> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final bg = (widget.selected || _hover)
        ? p.chromeHover
        : const Color(0x00000000);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: 30,
          margin: const EdgeInsets.symmetric(vertical: 1),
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
                    height: 14,
                    decoration: BoxDecoration(
                      color: p.accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight:
                        widget.selected ? FontWeight.w500 : FontWeight.w400,
                    color: p.textPrimary,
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

class Win11Button extends StatefulWidget {
  const Win11Button({
    super.key,
    required this.palette,
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final Win11Palette palette;
  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  State<Win11Button> createState() => _Win11ButtonState();
}

class _Win11ButtonState extends State<Win11Button> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final bg = widget.accent
        ? (_hover ? p.accentHover : p.accent)
        : (_hover ? p.cardHover : p.ctrlBg);
    final fg = widget.accent ? p.accentText : p.textPrimary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(4),
            border: widget.accent ? null : Border.all(color: p.ctrlBorder),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: widget.accent ? FontWeight.w500 : FontWeight.w400,
              color: fg,
            ),
          ),
        ),
      ),
    );
  }
}

class Win11InfoBar extends StatelessWidget {
  const Win11InfoBar({
    super.key,
    required this.palette,
    required this.message,
  });

  final Win11Palette palette;
  final String message;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: p.cardBg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: p.outerBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x59000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Text(
        message,
        style: TextStyle(fontSize: 12, color: p.textPrimary),
      ),
    );
  }
}

class CaptionIconMinimize extends StatelessWidget {
  const CaptionIconMinimize({super.key, required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: const Size(10, 10), painter: _MinPainter(color));
  }
}

class _MinPainter extends CustomPainter {
  _MinPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    canvas.drawLine(Offset(0.5, size.height / 2), Offset(size.width - 0.5, size.height / 2), paint);
  }

  @override
  bool shouldRepaint(_MinPainter oldDelegate) => oldDelegate.color != color;
}

class CaptionIconMaximize extends StatelessWidget {
  const CaptionIconMaximize({
    super.key,
    required this.color,
    required this.isMaximized,
  });
  final Color color;
  final bool isMaximized;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(10, 10),
      painter: _MaxPainter(color, isMaximized),
    );
  }
}

class _MaxPainter extends CustomPainter {
  _MaxPainter(this.color, this.isMaximized);
  final Color color;
  final bool isMaximized;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;
    if (!isMaximized) {
      canvas.drawRect(const Rect.fromLTWH(0.8, 0.8, 8.4, 8.4), paint);
    } else {
      canvas.drawRect(const Rect.fromLTWH(0.8, 2.6, 6.6, 6.6), paint);
      final path = Path()
        ..moveTo(2.6, 2.6)
        ..lineTo(2.6, 0.8)
        ..lineTo(9.2, 0.8)
        ..lineTo(9.2, 7.4)
        ..lineTo(7.4, 7.4);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_MaxPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.isMaximized != isMaximized;
}

class CaptionIconClose extends StatelessWidget {
  const CaptionIconClose({super.key, required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: const Size(10, 10), painter: _ClosePainter(color));
  }
}

class _ClosePainter extends CustomPainter {
  _ClosePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.05;
    canvas.drawLine(const Offset(0.8, 0.8), const Offset(9.2, 9.2), paint);
    canvas.drawLine(const Offset(9.2, 0.8), const Offset(0.8, 9.2), paint);
  }

  @override
  bool shouldRepaint(_ClosePainter oldDelegate) => oldDelegate.color != color;
}
