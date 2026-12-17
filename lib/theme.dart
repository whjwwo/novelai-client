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
  static const Duration sheet = Duration(milliseconds: 460);
  static const Duration fluid = Duration(milliseconds: 560);
  static const Duration dockShift = Duration(milliseconds: 580);
}

/// 原型阴影：--shadow-sm/md/lg 三档。
class AppShadow {
  AppShadow._();
  static const List<BoxShadow> sm = [
    BoxShadow(color: Color(0x0A000000), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x0F000000), blurRadius: 16, offset: Offset(0, 4)),
  ];
  static const List<BoxShadow> md = [
    BoxShadow(color: Color(0x0D000000), blurRadius: 6, offset: Offset(0, 2)),
    BoxShadow(color: Color(0x1F000000), blurRadius: 40, offset: Offset(0, 16)),
  ];
  static const List<BoxShadow> lg = [
    BoxShadow(color: Color(0x0F000000), blurRadius: 12, offset: Offset(0, 4)),
    BoxShadow(color: Color(0x29000000), blurRadius: 64, offset: Offset(0, 28)),
  ];
  static const List<BoxShadow> sheet = [
    BoxShadow(color: Color(0x24000000), blurRadius: 48, offset: Offset(0, -12)),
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
    this.blur = 24,
    this.color = const Color(0xB3FFFFFF),
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.shadows,
    this.border,
  });
  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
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
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.fillSolid,
      selectedColor: AppColors.blue.withValues(alpha: 0.14),
      labelStyle: const TextStyle(fontSize: 13, color: AppColors.ink),
      side: BorderSide.none,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(99)),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: AppColors.blue,
      inactiveTrackColor: AppColors.fill2,
      thumbColor: Colors.white,
      overlayColor: AppColors.blue.withValues(alpha: 0.12),
      trackHeight: 4,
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
        borderSide:
            BorderSide(color: AppColors.blue.withValues(alpha: 0.45), width: 1.5),
      ),
    ),
  );
}
