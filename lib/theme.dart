import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 原型设计令牌（对照 NovelAI 客户端原型 HTML 的 CSS 变量与最终覆盖层）。
/// 颜色：--ink/--ink2/--ink3、--blue/--blue-deep、--red、--bg、
/// --card（白 78%）、--line（黑 8%）、--fill/--fill2（灰 12%/20%）。
class AppColors {
  AppColors._();
  static const Color ink = Color(0xFF1D1D1F);
  static const Color ink2 = Color(0xFF6E6E73);
  static const Color ink3 = Color(0xFFA1A1A6);
  static const Color blue = Color(0xFF0071E3);
  static const Color blueDeep = Color(0xFF0066CC);
  static const Color blueQuota = Color(0xFF0A64C8);
  static const Color red = Color(0xFFD70015);
  static const Color orange = Color(0xFFE07B00);
  static const Color bg = Color(0xFFF5F5F7);
  static const Color cardSolid = Color(0xFFFFFFFF);
  static const Color card = Color(0xB8FFFFFF); // rgba(255,255,255,.72)
  static const Color line = Color(0x12000000); // rgba(0,0,0,.07)
  static const Color fill = Color(0x1A787880); // rgba(120,120,128,.10)
  static const Color fill2 = Color(0x29787880); // rgba(120,120,128,.16)
  static const Color fillSolid = Color(0xFFECECF0); // fill 在浅底上的等效实色
  static const Color separator = Color(0xFFE5E5EA);
  static const Color blueTint = Color(0xFFEAF3FE);
  // 补全分类色（原型 .ac-dot.c0–c4）
  static const Color catGeneral = blue;
  static const Color catArtist = Color(0xFF8944AB);
  static const Color catCopyright = Color(0xFFE86A00);
  static const Color catCharacter = Color(0xFFE0315B);
  static const Color catMeta = Color(0xFF8E8E93);
}

/// 圆角刻度（原型实际取值：抽屉 22、面板 28、卡片 14/16、胶囊 99）。
class AppRadius {
  AppRadius._();
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 14;
  static const double xl = 16;
  static const double dock = 16; // --dock-r
  static const double sheet = 22;
  static const double panel = 28;
  static const double pill = 99;
}

/// 间距与关键尺寸（--edge 16、--gen-h 56、--fab 60、胶囊高 40）。
class AppSpace {
  AppSpace._();
  static const double edge = 16;
  static const double edgeTight = 14;
  static const double gap = 8;
  static const double gapLg = 10;
  static const double cardPad = 14;
  static const double capsuleH = 40;
  static const double genH = 56;
  static const double sheetGenH = 48;
  static const double fab = 60;
  static const double acRowH = 42;
  static const double acCatH = 27;
  static const double codeFont = 12.5;
}

/// 动效：原型 --ease cubic-bezier(.32,.72,.24,1)，
/// --fluid-spring cubic-bezier(.34,1.32,.42,1)。
class AppMotion {
  AppMotion._();
  static const Curve ease = Cubic(0.32, 0.72, 0.24, 1);
  static const Curve fluidSpring = Cubic(0.34, 1.32, 0.42, 1);
  static const Curve toastSpring = Cubic(0.34, 1.28, 0.42, 1);
  static const Duration fast = Duration(milliseconds: 180);
  static const Duration normal = Duration(milliseconds: 300);
  static const Duration sheet = Duration(milliseconds: 340);
  static const Duration fluid = Duration(milliseconds: 380);
  static const Duration dockShift = Duration(milliseconds: 380);
}

/// 原型阴影：--shadow-sm/md/lg 三档。
class AppShadow {
  AppShadow._();
  static const List<BoxShadow> sm = [
    BoxShadow(color: Color(0x0A000000), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x0F000000), blurRadius: 16, offset: Offset(0, 4)),
  ];
  static const List<BoxShadow> md = [
    BoxShadow(color: Color(0x1A000000), blurRadius: 20, offset: Offset(0, 8)),
  ];
  static const List<BoxShadow> lg = [
    BoxShadow(color: Color(0x24000000), blurRadius: 32, offset: Offset(0, 16)),
  ];
  static const List<BoxShadow> sheet = [
    BoxShadow(color: Color(0x1F000000), blurRadius: 24, offset: Offset(0, -8)),
  ];
}

/// 毛玻璃面（原型 backdrop-filter: blur(24px) saturate(1.6~1.8)）。
class Frosted extends StatelessWidget {
  final Widget child;
  final double blur;
  final Color color;
  final BorderRadius borderRadius;
  final List<BoxShadow>? shadows;
  final Border? border;
  const Frosted({
    super.key,
    required this.child,
    this.blur = 8,
    this.color = const Color(0xD9FFFFFF),
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.shadows,
    this.border,
  });
  @override
  Widget build(BuildContext context) {
    // 流畅度根治：彻底移除 BackdropFilter。面板展开动画期间毛玻璃会逐帧
    // 对底下整张大图重算模糊，是掉帧主因；改高不透明实底+发丝边+单层
    // 轻阴影维持质感。颜色变化走 AnimatedContainer 只重绘颜色层，
    // child 子树不重建（氛围呼吸不牵动整栏）。
    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: shadows,
        ),
        child: ClipRRect(
          borderRadius: borderRadius,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 600),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: color,
              borderRadius: borderRadius,
              border: border ??
                  Border.all(color: const Color(0x9EFFFFFF), width: 1),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 全应用主题：把 toast / 抽屉 / AppBar / 按钮 / chip / slider 规格收进来，
/// 与原型组件数值一致，避免各屏自成一套。
ThemeData buildAppTheme() {
  return ThemeData(
    useMaterial3: true,
    scaffoldBackgroundColor: AppColors.bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.blue,
      brightness: Brightness.light,
    ).copyWith(
      primary: AppColors.blue,
      surface: AppColors.cardSolid,
      onSurface: AppColors.ink,
    ),
    textTheme: const TextTheme(
      titleLarge: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.4,
          color: AppColors.ink),
      titleMedium: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.34,
          color: AppColors.ink),
      titleSmall: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.15,
          color: AppColors.ink),
      bodyMedium: TextStyle(fontSize: 14, color: AppColors.ink),
      bodySmall: TextStyle(fontSize: 12.5, color: AppColors.ink2),
      labelSmall: TextStyle(fontSize: 11, color: AppColors.ink3),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.bg,
      foregroundColor: AppColors.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.34,
        color: AppColors.ink,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xC7FFFFFF),
      contentTextStyle: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.13,
        color: AppColors.ink,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xA6FFFFFF)),
      ),
      elevation: 0,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xDBFFFFFF),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.blue,
        foregroundColor: Colors.white,
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.fillSolid,
      selectedColor: AppColors.blue.withValues(alpha: 0.14),
      labelStyle: const TextStyle(fontSize: 13, color: AppColors.ink),
      side: BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: AppColors.blue,
      inactiveTrackColor: AppColors.fill2,
      thumbColor: Colors.white,
      overlayColor: AppColors.blue.withValues(alpha: 0.12),
      trackHeight: 3,
      thumbShape:
          const RoundSliderThumbShape(enabledThumbRadius: 9, elevation: 2),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.white : null),
      trackColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected)
              ? AppColors.blue
              : const Color(0x38787880)),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.line,
      thickness: 0.5,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.fillSolid,
      hintStyle: const TextStyle(fontSize: 13, color: AppColors.ink3),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
            color: AppColors.blue.withValues(alpha: 0.45), width: 1.5),
      ),
    ),
  );
}

/// 顶部居中浮动毛玻璃胶囊 Toast（原型形态）：白毛玻璃、圆角 99、
/// 蓝色对勾、可带费用徽标，下落淡入，约 1.6 秒自动消失。
OverlayEntry? _topToastEntry;

void showTopToast(BuildContext context, String message,
    {String? badge, String? actionLabel, VoidCallback? onAction}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  _topToastEntry?.remove();
  _topToastEntry = null;
  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) => _TopToast(
      message: message,
      badge: badge,
      actionLabel: actionLabel,
      onAction: onAction,
      onDone: () {
        if (_topToastEntry == entry) _topToastEntry = null;
        entry.remove();
      },
    ),
  );
  _topToastEntry = entry;
  overlay.insert(entry);
}

class _TopToast extends StatefulWidget {
  final String message;
  final String? badge;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onDone;
  const _TopToast(
      {required this.message,
      this.badge,
      this.actionLabel,
      this.onAction,
      required this.onDone});
  @override
  State<_TopToast> createState() => _TopToastState();
}

class _TopToastState extends State<_TopToast> {
  bool _shown = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _shown = true);
    });
    // 带撤销等操作时停留更久，给足点按时间
    final hold = widget.actionLabel != null ? 3200 : 1500;
    Future.delayed(Duration(milliseconds: hold), () {
      if (mounted) setState(() => _shown = false);
    });
    Future.delayed(Duration(milliseconds: hold + 350), widget.onDone);
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top + 62;
    return Positioned(
      top: top,
      left: 16,
      right: 16,
      child: IgnorePointer(
        ignoring: widget.actionLabel == null,
        child: Center(
          child: AnimatedSlide(
            offset: _shown ? Offset.zero : const Offset(0, -0.6),
            duration: const Duration(milliseconds: 340),
            curve: AppMotion.toastSpring,
            child: AnimatedOpacity(
              opacity: _shown ? 1 : 0,
              duration: const Duration(milliseconds: 260),
              child: Frosted(
                blur: 8,
                color: const Color(0xF0FFFFFF),
                borderRadius: BorderRadius.circular(99),
                shadows: AppShadow.md,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.check_circle,
                        size: 17, color: AppColors.blue),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(widget.message,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.13,
                              color: AppColors.ink,
                              decoration: TextDecoration.none)),
                    ),
                    if (widget.actionLabel != null) ...[
                      const SizedBox(width: 10),
                      GestureDetector(
                        onTap: () {
                          widget.onAction?.call();
                          if (mounted) setState(() => _shown = false);
                          Future.delayed(
                              const Duration(milliseconds: 300), widget.onDone);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 11, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppColors.blue.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(widget.actionLabel!,
                              style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.blueDeep,
                                  decoration: TextDecoration.none)),
                        ),
                      ),
                    ],
                    if (widget.badge != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.fill,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(widget.badge!,
                            style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink2,
                                decoration: TextDecoration.none)),
                      ),
                    ],
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 圆角 28 毛玻璃浮动面板（原型功能面板形态，替代底部抽屉）：
/// 四周留边、底部悬浮、弹簧上浮淡入，点遮罩关闭。
Future<T?> showFrostedPanel<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  double maxHeightFactor = 0.88,
  bool dragToClose = false,
}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: const Color(0x33000000),
    transitionDuration: const Duration(milliseconds: 340),
    pageBuilder: (context, animation, secondary) {
      final media = MediaQuery.of(context);
      return Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
              12, media.padding.top + 12, 12, 12 + media.viewInsets.bottom),
          child: ConstrainedBox(
            constraints:
                BoxConstraints(maxHeight: media.size.height * maxHeightFactor),
            child: _DragClosePanel(
              enabled: dragToClose,
              child: Frosted(
                blur: 6,
                color: const Color(0xF5FFFFFF),
                borderRadius: BorderRadius.circular(AppRadius.panel),
                shadows: AppShadow.lg,
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (dragToClose) const _PanelHandle(),
                    Flexible(child: builder(context)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (context, animation, secondary, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: AppMotion.fluidSpring);
      return FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position:
              Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero)
                  .animate(curved),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
            alignment: Alignment.bottomCenter,
            child: child,
          ),
        ),
      );
    },
  );
}

/// 面板顶部下拉手柄（提示词页同款）：拖动手柄区下拉关闭。
class _PanelHandle extends StatelessWidget {
  const _PanelHandle();
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 9, bottom: 2),
      child: Container(
        width: 38,
        height: 4.5,
        decoration: BoxDecoration(
          color: AppColors.separator,
          borderRadius: BorderRadius.circular(99),
        ),
      ),
    );
  }
}

/// 下拉关闭包裹：顶部 44px 手柄区拖动跟手下移，
/// 位移超 90 或快速下甩关闭，否则弹簧回弹。只动 Transform，
/// 局部刷新不重建面板内容，不与内部滑杆/滚动抢手势。
class _DragClosePanel extends StatefulWidget {
  final bool enabled;
  final Widget child;
  const _DragClosePanel({required this.enabled, required this.child});
  @override
  State<_DragClosePanel> createState() => _DragClosePanelState();
}

class _DragClosePanelState extends State<_DragClosePanel>
    with SingleTickerProviderStateMixin {
  final ValueNotifier<double> _dy = ValueNotifier(0);
  late final AnimationController _back = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 320));
  Animation<double>? _anim;

  @override
  void dispose() {
    _dy.dispose();
    _back.dispose();
    super.dispose();
  }

  void _springBack() {
    final anim = Tween<double>(begin: _dy.value, end: 0).animate(
        CurvedAnimation(parent: _back, curve: AppMotion.fluidSpring));
    _anim = anim;
    anim.addListener(() {
      if (mounted && identical(_anim, anim)) _dy.value = anim.value;
    });
    _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return ValueListenableBuilder<double>(
      valueListenable: _dy,
      builder: (c, dy, child) => Transform.translate(
        offset: Offset(0, dy),
        child: Opacity(
          opacity: (1 - dy / 420).clamp(0.55, 1.0),
          child: child,
        ),
      ),
      child: Stack(children: [
        widget.child,
        // 顶部手柄拖动区（透明，盖在面板顶部，不挡下方控件）
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 44,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragStart: (_) => _back.stop(),
            onVerticalDragUpdate: (d) {
              final next = _dy.value + d.delta.dy;
              // 上拉橡皮筋阻尼，下拉跟手
              _dy.value = next < 0 ? next * 0.25 : next;
            },
            onVerticalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (_dy.value > 90 || v > 650) {
                Navigator.of(context).maybePop();
              } else {
                _springBack();
              }
            },
            onVerticalDragCancel: _springBack,
          ),
        ),
      ]),
    );
  }
}

/// iOS 风格开关：51×31，白色滑块带阴影，开=苹果蓝，关=浅灰。
class IosSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool compact;
  const IosSwitch(
      {super.key,
      required this.value,
      required this.onChanged,
      this.compact = false});
  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Semantics(
      toggled: value,
      button: true,
      child: GestureDetector(
        onTap: enabled ? () => onChanged!(!value) : null,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: compact ? 44 : 51,
          height: compact ? 36 : 44,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              width: compact ? 42 : 51,
              height: compact ? 25 : 31,
              decoration: BoxDecoration(
                color: (value ? AppColors.blue : const Color(0xFFE3E3E8))
                    .withValues(alpha: enabled ? 1 : 0.45),
                borderRadius: BorderRadius.circular(99),
              ),
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOut,
                alignment: value ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  width: compact ? 21 : 27,
                  height: compact ? 21 : 27,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                          color: Color(0x29000000),
                          blurRadius: 6,
                          offset: Offset(0, 2)),
                      BoxShadow(
                          color: Color(0x14000000),
                          blurRadius: 1,
                          offset: Offset(0, 1)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// iOS 设置行：标题 15 / 副标题 12 灰，行高约 52，右侧 iOS 开关。
class SettingSwitchRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool compact;
  const SettingSwitchRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.compact = false,
  });
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: compact ? 46 : 52),
        child: Padding(
          padding:
              EdgeInsets.fromLTRB(16, compact ? 6 : 8, 12, compact ? 6 : 8),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: compact ? 14 : 15,
                          letterSpacing: -0.15,
                          color: AppColors.ink)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!,
                        style: const TextStyle(
                            fontSize: 12, height: 1.35, color: AppColors.ink2)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            IosSwitch(value: value, onChanged: onChanged, compact: compact),
          ]),
        ),
      ),
    );
  }
}

/// 设置分组内分隔线（左侧内缩 16）。
const Widget settingDivider = Padding(
  padding: EdgeInsets.only(left: 16),
  child: Divider(height: 0.5, thickness: 0.5, color: AppColors.separator),
);

/// 按压缩放反馈：按下 0.97 轻缩，松开弹簧回弹（顶部胶囊等小控件）。
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const Pressable({super.key, required this.child, this.onTap});
  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? 0.96 : 1,
        duration: const Duration(milliseconds: 160),
        curve: AppMotion.fluidSpring,
        child: widget.child,
      ),
    );
  }
}
