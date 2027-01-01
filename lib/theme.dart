import 'package:flutter/material.dart';

/// 一套完整色板（浅/深各一份，字段与 [AppColors] 一一对应）。
class _Palette {
  final Color ink, ink2, ink3, blue, blueDeep, blueQuota, red, orange;
  final Color bg, cardSolid, card, line, fill, fill2, fillSolid;
  final Color separator, blueTint, frosted, frostedBorder;
  final Color capsule, badge, scrim, pink, purple, purpleSoft, pinkSoft;
  final Color warnText, warnBg, rust;
  final Color catGeneral, catArtist, catCopyright, catCharacter, catMeta;
  const _Palette({
    required this.ink,
    required this.ink2,
    required this.ink3,
    required this.blue,
    required this.blueDeep,
    required this.blueQuota,
    required this.red,
    required this.orange,
    required this.bg,
    required this.cardSolid,
    required this.card,
    required this.line,
    required this.fill,
    required this.fill2,
    required this.fillSolid,
    required this.separator,
    required this.blueTint,
    required this.frosted,
    required this.frostedBorder,
    required this.capsule,
    required this.badge,
    required this.scrim,
    required this.pink,
    required this.purple,
    required this.purpleSoft,
    required this.pinkSoft,
    required this.warnText,
    required this.warnBg,
    required this.rust,
    required this.catGeneral,
    required this.catArtist,
    required this.catCopyright,
    required this.catCharacter,
    required this.catMeta,
  });
}

/// 浅色色板：原型设计令牌原值（对照原型 HTML 的 CSS 变量与最终覆盖层）。
/// --ink/--ink2/--ink3、--blue/--blue-deep、--red、--bg、
/// --card（白 72%）、--line（黑 7%）、--fill/--fill2（灰 10%/16%）。
const _Palette _lightPalette = _Palette(
  ink: Color(0xFF1D1D1F),
  ink2: Color(0xFF6E6E73),
  ink3: Color(0xFFA1A1A6),
  blue: Color(0xFF0071E3),
  blueDeep: Color(0xFF0066CC),
  blueQuota: Color(0xFF0A64C8),
  red: Color(0xFFD70015),
  orange: Color(0xFFE07B00),
  bg: Color(0xFFF5F5F7),
  cardSolid: Color(0xFFFFFFFF),
  card: Color(0xB8FFFFFF), // rgba(255,255,255,.72)
  line: Color(0x12000000), // rgba(0,0,0,.07)
  fill: Color(0x1A787880), // rgba(120,120,128,.10)
  fill2: Color(0x29787880), // rgba(120,120,128,.16)
  fillSolid: Color(0xFFECECF0), // fill 在浅底上的等效实色
  separator: Color(0xFFE5E5EA),
  blueTint: Color(0xFFEAF3FE),
  frosted: Color(0xF2FFFFFF), // 毛玻璃面（toast/面板/抽屉）
  frostedBorder: Color(0x9EFFFFFF),
  capsule: Color(0xE0FFFFFF), // 浮在图上的胶囊/小钮（88% 白）
  badge: Color(0xD9FFFFFF), // 图上徽章底（85% 白）
  scrim: Color(0x211D1D1F), // 浮层遮罩
  pink: Color(0xFFD64F8C), // 固定标签粉
  purple: Color(0xFF6B4FA1), // 画师测试紫
  purpleSoft: Color(0xFF8B6FC7),
  pinkSoft: Color(0xFFE86BA7),
  warnText: Color(0xFFB25E00), // 警示文字（橙底上可读）
  warnBg: Color(0xFFFFF3E8),
  rust: Color(0xFFB5472A), // 负面/警示红棕
  // 补全分类色（原型 .ac-dot.c0–c4）
  catGeneral: Color(0xFF0071E3),
  catArtist: Color(0xFF8944AB),
  catCopyright: Color(0xFFE86A00),
  catCharacter: Color(0xFFE0315B),
  catMeta: Color(0xFF8E8E93),
);

/// 深色色板：深灰蓝底（#101418 系），苍青蓝保留（文字用蓝提亮保对比），
/// 卡片深灰蓝、分隔线白低透明，无绿色。
const _Palette _darkPalette = _Palette(
  ink: Color(0xFFF2F4F7),
  ink2: Color(0xFFA8B2BE),
  ink3: Color(0xFF6E7A87),
  blue: Color(0xFF0071E3),
  blueDeep: Color(0xFF5EA9FF), // 深底上的文字蓝，提亮保可读
  blueQuota: Color(0xFF5EA9FF),
  red: Color(0xFFFF453A),
  orange: Color(0xFFFF9F0A),
  bg: Color(0xFF101418),
  cardSolid: Color(0xFF1B2129),
  card: Color(0xB81B2129), // rgba(27,33,41,.72)
  line: Color(0x1FFFFFFF), // rgba(255,255,255,.12)
  fill: Color(0x248A9BAE), // rgba(138,155,174,.14)
  fill2: Color(0x338A9BAE), // rgba(138,155,174,.20)
  fillSolid: Color(0xFF232B35), // fill 在深底上的等效实色
  separator: Color(0xFF2A333E),
  blueTint: Color(0xFF162A42),
  frosted: Color(0xF21B2129),
  frostedBorder: Color(0x2EFFFFFF), // rgba(255,255,255,.18)
  capsule: Color(0xE01B2129), // 深色胶囊（88% 深灰蓝），不再白块
  badge: Color(0xD91B2129),
  scrim: Color(0x59000000),
  pink: Color(0xFFFF7AB0),
  purple: Color(0xFFB79CFF),
  purpleSoft: Color(0xFFC4A8FF),
  pinkSoft: Color(0xFFFF9AC4),
  warnText: Color(0xFFFFB340),
  warnBg: Color(0xFF3A2A12),
  rust: Color(0xFFFF8A70),
  catGeneral: Color(0xFF2E9BFF),
  catArtist: Color(0xFFBF7FE0),
  catCopyright: Color(0xFFFF9F45),
  catCharacter: Color(0xFFFF5C85),
  catMeta: Color(0xFF8E9AA8),
);

/// 可切换色板：字段非 const，[applyBrightness] 在浅/深两套间整体赋值。
///
/// 注意：`const TextStyle(color: AppColors.ink)` 之类 const 用法不再合法，
/// 须去掉 const。切换后须重建界面（setState / 重建 MaterialApp），
/// 已构建的 widget 不会自动变色。
class AppColors {
  AppColors._();

  /// 当前生效的明暗（默认浅色，与历史行为一致）。
  static Brightness brightness = Brightness.light;
  static bool get isDark => brightness == Brightness.dark;

  static Color ink = _lightPalette.ink;
  static Color ink2 = _lightPalette.ink2;
  static Color ink3 = _lightPalette.ink3;
  static Color blue = _lightPalette.blue;
  static Color blueDeep = _lightPalette.blueDeep;
  static Color blueQuota = _lightPalette.blueQuota;
  static Color red = _lightPalette.red;
  static Color orange = _lightPalette.orange;
  static Color bg = _lightPalette.bg;
  static Color cardSolid = _lightPalette.cardSolid;
  static Color card = _lightPalette.card;
  static Color line = _lightPalette.line;
  static Color fill = _lightPalette.fill;
  static Color fill2 = _lightPalette.fill2;
  static Color fillSolid = _lightPalette.fillSolid;
  static Color separator = _lightPalette.separator;
  static Color blueTint = _lightPalette.blueTint;

  /// 毛玻璃面实色（toast/浮动面板/抽屉），替代各处硬编码的白色。
  static Color frosted = _lightPalette.frosted;

  /// 毛玻璃面发丝边。
  static Color frostedBorder = _lightPalette.frostedBorder;

  /// 浮在图上的胶囊/小钮底色（深色下为深灰蓝，不再硬编码白）。
  static Color capsule = _lightPalette.capsule;

  /// 图上徽章底色。
  static Color badge = _lightPalette.badge;

  /// 浮层遮罩。
  static Color scrim = _lightPalette.scrim;
  static Color pink = _lightPalette.pink;
  static Color purple = _lightPalette.purple;
  static Color purpleSoft = _lightPalette.purpleSoft;
  static Color pinkSoft = _lightPalette.pinkSoft;
  static Color warnText = _lightPalette.warnText;
  static Color warnBg = _lightPalette.warnBg;
  static Color rust = _lightPalette.rust;
  static Color catGeneral = _lightPalette.catGeneral;
  static Color catArtist = _lightPalette.catArtist;
  static Color catCopyright = _lightPalette.catCopyright;
  static Color catCharacter = _lightPalette.catCharacter;
  static Color catMeta = _lightPalette.catMeta;

  /// 按 [brightness] 整体切换色板。幂等；切换后由调用方重建界面。
  static void applyBrightness(Brightness brightness) {
    AppColors.brightness = brightness;
    final p = brightness == Brightness.dark ? _darkPalette : _lightPalette;
    ink = p.ink;
    ink2 = p.ink2;
    ink3 = p.ink3;
    blue = p.blue;
    blueDeep = p.blueDeep;
    blueQuota = p.blueQuota;
    red = p.red;
    orange = p.orange;
    bg = p.bg;
    cardSolid = p.cardSolid;
    card = p.card;
    line = p.line;
    fill = p.fill;
    fill2 = p.fill2;
    fillSolid = p.fillSolid;
    separator = p.separator;
    blueTint = p.blueTint;
    frosted = p.frosted;
    frostedBorder = p.frostedBorder;
    capsule = p.capsule;
    badge = p.badge;
    scrim = p.scrim;
    pink = p.pink;
    purple = p.purple;
    purpleSoft = p.purpleSoft;
    pinkSoft = p.pinkSoft;
    warnText = p.warnText;
    warnBg = p.warnBg;
    rust = p.rust;
    catGeneral = p.catGeneral;
    catArtist = p.catArtist;
    catCopyright = p.catCopyright;
    catCharacter = p.catCharacter;
    catMeta = p.catMeta;
  }
}

/// 圆角刻度（原型实际取值：抽屉 22、面板 28、卡片 14/16、胶囊 99）。
class AppRadius {
  AppRadius._();
  static const double xs = 6;
  static const double sm = 8;
  static const double chip = 10;
  static const double md = 12;
  static const double lg = 14;
  static const double xl = 16;
  static const double dock = 16; // --dock-r
  static const double cardXl = 18;
  static const double float = 20; // 浮动操作台/胶囊组
  static const double sheet = 22;
  static const double panel = 28;
  static const double pill = 99;
}

/// 画廊→详情 Hero 飞行组件：只飞圆角裁剪的图片本身。
/// 默认 shuttle 用详情页 imageBox（带阴影+底色 Container），矩形形变时
/// 阴影与底色在四角露出成「四个边框角」；这里去掉阴影/底色，
/// 圆角随飞行在卡片 lg 与详情 float 之间插值。
HeroFlightShuttleBuilder galleryHeroShuttle(ImageProvider image) {
  return (context, animation, direction, fromContext, toContext) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final t = direction == HeroFlightDirection.push
            ? animation.value
            : 1 - animation.value;
        final radius = AppRadius.lg + (AppRadius.float - AppRadius.lg) * t;
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          clipBehavior: Clip.antiAlias,
          child: child,
        );
      },
      child: Image(
        // 飞行只用已解码的缩略图尺寸，避免原图解码卡顿后跳变归位
        image: ResizeImage(image, width: 600),
        fit: BoxFit.cover,
        gaplessPlayback: true,
      ),
    );
  };
}

/// Hero 线性轨迹：默认弧线轨迹会让图片绕弯后归位，看着卡顿。
RectTween galleryHeroRectTween(Rect? begin, Rect? end) =>
    RectTween(begin: begin, end: end);

/// Hero 飞行期间原位占位：填实底圆角块，避免卡片阴影/边框只剩四角。
Widget galleryHeroPlaceholder(double radius) {
  return Container(
    decoration: BoxDecoration(
      color: AppColors.fillSolid,
      borderRadius: BorderRadius.circular(radius),
    ),
  );
}

/// 间距与关键尺寸（--edge 16、--gen-h 56、--fab 60、胶囊高 40）。
class AppSpace {
  AppSpace._();
  static const double xs = 4;
  static const double sm = 6;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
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

  /// 面色；null 时用当前色板的 [AppColors.frosted]（随深浅切换）。
  final Color? color;
  final BorderRadius borderRadius;
  final List<BoxShadow>? shadows;
  final Border? border;
  const Frosted({
    super.key,
    required this.child,
    this.blur = 8,
    this.color,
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
              color: color ?? AppColors.frosted,
              borderRadius: borderRadius,
              border: border ??
                  Border.all(color: AppColors.frostedBorder, width: 1),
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
///
/// [brightness] 决定返回哪套 ThemeData（默认浅色，兼容旧调用）。
/// 本函数不改动 [AppColors] 全局色板——MaterialApp 的 theme/darkTheme
/// 可同时构建两套；当前生效色板由调用方按实际明暗
/// [AppColors.applyBrightness] 后重建界面。
ThemeData buildAppTheme({Brightness brightness = Brightness.light}) {
  final p = brightness == Brightness.dark ? _darkPalette : _lightPalette;
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    scaffoldBackgroundColor: p.bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.blue,
      brightness: brightness,
    ).copyWith(
      primary: p.blue,
      surface: p.cardSolid,
      onSurface: p.ink,
    ),
    textTheme: TextTheme(
      titleLarge: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.4,
          color: p.ink),
      titleMedium: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.34,
          color: p.ink),
      titleSmall: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.15,
          color: p.ink),
      bodyMedium: TextStyle(fontSize: 14, color: p.ink),
      bodySmall: TextStyle(fontSize: 12.5, color: p.ink2),
      labelSmall: TextStyle(fontSize: 12, color: p.ink3),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.34,
        color: p.ink,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.frosted,
      contentTextStyle: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.13,
        color: p.ink,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.frostedBorder),
      ),
      elevation: 0,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.frosted,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.blue,
        foregroundColor: Colors.white,
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.fillSolid,
      selectedColor: p.blue.withValues(alpha: 0.14),
      labelStyle: TextStyle(fontSize: 13, color: p.ink),
      side: BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: p.blue,
      inactiveTrackColor: p.fill2,
      thumbColor: Colors.white,
      overlayColor: p.blue.withValues(alpha: 0.12),
      trackHeight: 3,
      thumbShape:
          const RoundSliderThumbShape(enabledThumbRadius: 9, elevation: 2),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.white : null),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.blue : p.fill2),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    dividerTheme: DividerThemeData(
      color: p.line,
      thickness: 0.5,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.fillSolid,
      hintStyle: TextStyle(fontSize: 13, color: p.ink3),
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
        borderSide:
            BorderSide(color: p.blue.withValues(alpha: 0.45), width: 1.5),
      ),
    ),
  );
}

/// 顶部居中浮动毛玻璃胶囊 Toast（原型形态）：白毛玻璃、圆角 99、
/// 蓝色对勾、可带费用徽标，下落淡入，约 1.6 秒自动消失。
OverlayEntry? _topToastEntry;

void showTopToast(BuildContext context, String message,
    {String? badge,
    String? actionLabel,
    VoidCallback? onAction,
    bool isError = false}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final prev = _topToastEntry;
  _topToastEntry = null;
  if (prev != null && prev.mounted) prev.remove();
  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) => _TopToast(
      message: message,
      badge: badge,
      actionLabel: actionLabel,
      onAction: onAction,
      isError: isError,
      onDone: () {
        // 新 Toast 已顶掉本条时 entry 已不在 Overlay 里，
        // 再 remove 会抛 Null check（日志实证 theme.dart 双删）。
        if (_topToastEntry == entry) _topToastEntry = null;
        if (entry.mounted) entry.remove();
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
  final bool isError;
  final VoidCallback onDone;
  const _TopToast(
      {required this.message,
      this.badge,
      this.actionLabel,
      this.onAction,
      this.isError = false,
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
    final hold =
        widget.actionLabel != null ? 3200 : (widget.isError ? 2800 : 1500);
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
                color: AppColors.frosted,
                borderRadius: BorderRadius.circular(99),
                shadows: AppShadow.md,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(
                        widget.isError
                            ? Icons.error_outline
                            : Icons.check_circle,
                        size: 17,
                        color: widget.isError ? AppColors.red : AppColors.blue),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(widget.message,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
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
                              style: TextStyle(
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
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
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

  /// 筛选/菜单类面板用近不透明实底（cardSolid），避免身后卡片徽章透出
  /// 与选项文字重叠（画廊审计 P0-1）；默认保持原毛玻璃面。
  bool opaque = false,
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
                color: opaque ? AppColors.cardSolid : AppColors.frosted,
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
    final anim = Tween<double>(begin: _dy.value, end: 0)
        .animate(CurvedAnimation(parent: _back, curve: AppMotion.fluidSpring));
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
                color: (value ? AppColors.blue : AppColors.fillSolid)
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
    // onChanged=null 为依赖禁用态（父开关关闭）：整行置灰，不装可调
    final disabled = onChanged == null;
    return InkWell(
      onTap: disabled ? null : () => onChanged!(!value),
      child: Opacity(
        opacity: disabled ? 0.42 : 1,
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
                        style: TextStyle(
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
      ),
    );
  }
}

/// 设置分组内分隔线（左侧内缩 16）。非 const：颜色随色板切换，
/// 用法不变（`settingDivider`），但不能放进 const 列表。
Widget get settingDivider => Padding(
      padding: const EdgeInsets.only(left: 16),
      child: Divider(height: 0.5, thickness: 0.5, color: AppColors.separator),
    );

/// 按压缩放反馈：按下 0.96 轻缩，松开弹簧回弹（顶部胶囊等小控件）。
/// 主要自绘按钮统一走它：自带 Semantics 按钮语义，长按可挂 [onLongPress]，
/// 纯图标按钮再传 [tooltip] 给长按提示（有文字标签的不用传，避免重复）。
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 无障碍标签；null 时不加语义（子控件已有文字时读屏可直接读）。
  final String? semanticLabel;
  final String? tooltip;
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.semanticLabel,
    this.tooltip,
  });
  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    Widget result = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onTapDown: enabled ? (_) => setState(() => _down = true) : null,
      onTapUp: enabled ? (_) => setState(() => _down = false) : null,
      onTapCancel: enabled ? () => setState(() => _down = false) : null,
      child: AnimatedScale(
        scale: _down ? 0.96 : 1,
        duration: const Duration(milliseconds: 160),
        curve: AppMotion.fluidSpring,
        child: widget.child,
      ),
    );
    if (widget.semanticLabel != null) {
      result = Semantics(
        button: true,
        enabled: enabled,
        label: widget.semanticLabel,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: ExcludeSemantics(child: result),
      );
    }
    if (widget.tooltip != null) {
      result = Tooltip(message: widget.tooltip!, child: result);
    }
    return result;
  }
}

/// 错误 Toast 统一口径：「发生了什么 + 怎么办」。
/// [what] 说清失败的事（含原因），[next] 给下一步动作；
/// 红色图标区分于成功提示，停留更久方便读完。
void showErrorToast(BuildContext context, String what,
    {String? next, String? actionLabel, VoidCallback? onAction}) {
  final msg = (next == null || next.isEmpty) ? what : '$what，$next';
  showTopToast(context, msg,
      isError: true, actionLabel: actionLabel, onAction: onAction);
}

/// 统一空状态：看板娘（可选）+ 一句话标题 + 一句说明 + 一个主动作
/// （可再带一个次动作）。各页空/无结果状态共用，不再各写一套样式。
class AppEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  /// 看板娘图（assets 路径）；null 时只显示图标圆。
  final String? mascotAsset;
  final double mascotHeight;
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
    this.mascotAsset,
    this.mascotHeight = 150,
  });
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.xxl),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (mascotAsset != null) ...[
            Image.asset(mascotAsset!,
                height: mascotHeight,
                fit: BoxFit.contain,
                cacheHeight: (mascotHeight * 3).round()),
            const SizedBox(height: AppSpace.gap),
          ],
          Container(
            width: 64,
            height: 64,
            decoration:
                BoxDecoration(color: AppColors.fill, shape: BoxShape.circle),
            child: Icon(icon, size: 30, color: AppColors.ink2),
          ),
          const SizedBox(height: AppSpace.lg),
          Text(title,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink)),
          if (message != null) ...[
            const SizedBox(height: AppSpace.sm),
            Text(message!,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 13, height: 1.55, color: AppColors.ink2)),
          ],
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: AppSpace.xl),
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.blue,
                  minimumSize: const Size(168, 48),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.pill))),
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
          if (secondaryLabel != null && onSecondary != null) ...[
            const SizedBox(height: AppSpace.gapLg),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size(168, 48),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.pill)),
                  side:
                      BorderSide(color: AppColors.blue.withValues(alpha: 0.4))),
              onPressed: onSecondary,
              child: Text(secondaryLabel!,
                  style: TextStyle(color: AppColors.blueDeep)),
            ),
          ],
        ]),
      ),
    );
  }
}

/// 横滑行 + 边缘渐隐：内容溢出时可横滑，哪侧还有内容哪侧渐隐提示。
/// 用于助手顶栏胶囊等一行装不下的控件组，避免换行挤压或截断。
class FadeScrollRow extends StatefulWidget {
  final List<Widget> children;
  final double spacing;
  const FadeScrollRow({super.key, required this.children, this.spacing = 6});
  @override
  State<FadeScrollRow> createState() => _FadeScrollRowState();
}

class _FadeScrollRowState extends State<FadeScrollRow> {
  final _controller = ScrollController();
  bool _fadeLeft = false;
  bool _fadeRight = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void didUpdateWidget(FadeScrollRow old) {
    super.didUpdateWidget(old);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  void _update() {
    if (!mounted || !_controller.hasClients) return;
    final pos = _controller.position;
    final left = pos.pixels > 2;
    final right = pos.pixels < pos.maxScrollExtent - 2;
    if (left != _fadeLeft || right != _fadeRight) {
      setState(() {
        _fadeLeft = left;
        _fadeRight = right;
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = SingleChildScrollView(
      controller: _controller,
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < widget.children.length; i++) ...[
          if (i > 0) SizedBox(width: widget.spacing),
          widget.children[i],
        ],
      ]),
    );
    if (!_fadeLeft && !_fadeRight) return row;
    return ShaderMask(
      shaderCallback: (rect) => LinearGradient(
        colors: [
          _fadeLeft ? Colors.transparent : Colors.black,
          Colors.black,
          Colors.black,
          _fadeRight ? Colors.transparent : Colors.black,
        ],
        stops: const [0, 0.06, 0.94, 1],
      ).createShader(rect),
      blendMode: BlendMode.dstIn,
      child: row,
    );
  }
}
