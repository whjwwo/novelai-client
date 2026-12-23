import 'dart:io';

import 'package:flutter/material.dart';

import 'theme.dart';

/// 原图 vs 超分图对比：中间可拖动分割线，左原图、右超分，
/// 两图同框同缩放对齐，拖线揭示细节差异。
/// 拖动只更新 ValueNotifier + ClipRect，局部刷新、无 BackdropFilter。
class CompareView extends StatefulWidget {
  final String originalPath;
  final String upscaledPath;
  final String scaleLabel; // 如 x2
  final double aspectRatio; // 原图宽/高
  const CompareView({
    super.key,
    required this.originalPath,
    required this.upscaledPath,
    required this.scaleLabel,
    required this.aspectRatio,
  });

  @override
  State<CompareView> createState() => _CompareViewState();
}

class _CompareViewState extends State<CompareView> {
  final ValueNotifier<double> _split = ValueNotifier(0.5);
  bool _zoom = false;

  @override
  void dispose() {
    _split.dispose();
    super.dispose();
  }

  void _update(Offset local, double width) {
    if (width <= 0) return;
    _split.value = (local.dx / width).clamp(0.02, 0.98);
  }

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: widget.aspectRatio <= 0 ? 832 / 1216 : widget.aspectRatio,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _update(d.localPosition, w),
            onHorizontalDragStart: (d) => _update(d.localPosition, w),
            onHorizontalDragUpdate: (d) => _update(d.localPosition, w),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.cardXl),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 底层：超分图（右侧揭示）；放大态居中 2.2 倍看细节
                  AnimatedScale(
                    scale: _zoom ? 2.2 : 1,
                    duration: const Duration(milliseconds: 260),
                    child: RepaintBoundary(
                    child: SizedBox.expand(
                    child: Image.file(
                      File(widget.upscaledPath),
                      fit: BoxFit.cover,
                      cacheWidth: 1440,
                      errorBuilder: (_, __, ___) => ColoredBox(
                        color: AppColors.fillSolid,
                        child: Center(child: Text('超分图加载失败')),
                      ),
                    ),
                    ),
                    ),
                  ),
                  // 上层：原图，只显示分割线左侧
                  ValueListenableBuilder<double>(
                    valueListenable: _split,
                    builder: (context, split, child) => ClipRect(
                      clipper: _LeftClipper(split),
                      child: child,
                    ),
                    child: AnimatedScale(
                      scale: _zoom ? 2.2 : 1,
                      duration: const Duration(milliseconds: 260),
                      child: RepaintBoundary(
                      child: SizedBox.expand(
                      child: Image.file(
                        File(widget.originalPath),
                        fit: BoxFit.cover,
                        cacheWidth: 1080,
                        errorBuilder: (_, __, ___) => ColoredBox(
                          color: AppColors.fillSolid,
                          child: Center(child: Text('原图加载失败')),
                        ),
                      ),
                      ),
                      ),
                    ),
                  ),
                  // 角标
                  const Positioned(
                    left: 10,
                    top: 10,
                    child: _CompareBadge('原图'),
                  ),
                  Positioned(
                    right: 10,
                    top: 10,
                    child: _CompareBadge('超分 ${widget.scaleLabel}'),
                  ),
                  // 分割线 + 手柄
                  ValueListenableBuilder<double>(
                    valueListenable: _split,
                    builder: (context, split, _) {
                      final x = w * split;
                      return Stack(children: [
                        Positioned(
                          left: x - 1,
                          top: 0,
                          bottom: 0,
                          width: 2,
                          child: const ColoredBox(color: Colors.white),
                        ),
                        Positioned(
                          left: x - 19,
                          top: h / 2 - 19,
                          width: 38,
                          height: 38,
                          child: Container(
                            decoration: BoxDecoration(
                              color: AppColors.cardSolid,
                              shape: BoxShape.circle,
                              boxShadow: AppShadow.md,
                            ),
                            child: Icon(Icons.swap_horiz,
                                size: 20, color: AppColors.blueDeep),
                          ),
                        ),
                      ]);
                    },
                  ),
                  Positioned(
                    right: 10,
                    bottom: 10,
                    child: GestureDetector(
                      onTap: () => setState(() => _zoom = !_zoom),
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.cardSolid,
                          shape: BoxShape.circle,
                          boxShadow: AppShadow.md,
                        ),
                        child: Icon(
                            _zoom ? Icons.zoom_out : Icons.zoom_in,
                            size: 20,
                            color: AppColors.blueDeep),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _LeftClipper extends CustomClipper<Rect> {
  final double fraction;
  const _LeftClipper(this.fraction);

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(_LeftClipper old) => old.fraction != fraction;
}

class _CompareBadge extends StatelessWidget {
  final String text;
  const _CompareBadge(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x8C1D1D1F),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 全屏对比页（画廊超分详情进入）。
class ComparePage extends StatelessWidget {
  final String originalPath;
  final String upscaledPath;
  final String scaleLabel;
  final double aspectRatio;
  final VoidCallback? onSave;
  final VoidCallback? onExport;
  const ComparePage({
    super.key,
    required this.originalPath,
    required this.upscaledPath,
    required this.scaleLabel,
    required this.aspectRatio,
    this.onSave,
    this.onExport,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(children: [
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: AppColors.capsule,
                    shape: BoxShape.circle,
                    boxShadow: AppShadow.sm,
                  ),
                  child: Icon(Icons.chevron_left,
                      size: 26, color: AppColors.ink),
                ),
              ),
              Expanded(
                child: Text(
                  '原图 / 超分对比',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink),
                ),
              ),
              const SizedBox(width: 44),
            ]),
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: CompareView(
                  originalPath: originalPath,
                  upscaledPath: upscaledPath,
                  scaleLabel: scaleLabel,
                  aspectRatio: aspectRatio,
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('左右拖动分割线查看细节差异',
                style: TextStyle(fontSize: 12.5, color: AppColors.ink2)),
          ),
          if (onSave != null || onExport != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Row(children: [
                if (onSave != null)
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.blue,
                        minimumSize: const Size.fromHeight(48),
                      ),
                      onPressed: onSave,
                      child: const Text('保存超分图到相册'),
                    ),
                  ),
                if (onSave != null && onExport != null)
                  const SizedBox(width: 10),
                if (onExport != null)
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                      onPressed: onExport,
                      child: const Text('导出到…'),
                    ),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}
