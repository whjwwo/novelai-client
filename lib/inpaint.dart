import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'gen_logic.dart';
import 'theme.dart';

// 与 main.dart 顶部常量同值，但用下划线私有命名，避免 import 后冲突。
Color get _blue => AppColors.blue; // getter：随深浅色板切换，不快照
Color get _ink => AppColors.ink; // getter：随深浅色板切换，不快照
Color get _gray => AppColors.ink2; // getter：随深浅色板切换，不快照
Color get _bg => AppColors.bg; // getter：随深浅色板切换，不快照
Color get _card => AppColors.fillSolid; // getter：随深浅色板切换，不快照
Color get _orange => AppColors.orange; // getter：随深浅色板切换，不快照
/// [prompt] 为输入框当前文本，[width]/[height] 为原图与蒙版统一的
/// 发送尺寸（审计 P1-2）。回调完成或抛错后页面恢复按钮状态；
/// 是否关闭页面由调用方决定。
typedef InpaintGenerateCallback = Future<void> Function(
    Uint8List maskPng, String prompt, int width, int height);

/// 一笔蒙版笔画。坐标全部归一化，与显示尺寸/导出尺寸解耦：
/// - [points]：原图归一化坐标（x、y 各 0~1）；
/// - [brushRatio]：笔刷直径相对图宽的比例，显示/导出时乘以对应宽度；
/// - [erase]：橡皮笔画，绘制时以 BlendMode.clear 从蒙版层擦除。
class InpaintStroke {
  final List<Offset> points;
  final double brushRatio;
  final bool erase;

  InpaintStroke({
    required this.points,
    required this.brushRatio,
    required this.erase,
  });
}

Offset _denormalize(Offset p, Size size) =>
    Offset(p.dx * size.width, p.dy * size.height);

/// 把笔画画到 [canvas] 的 [size] 区域：先 saveLayer 建独立蒙版层，
/// 橡皮笔画在层内 BlendMode.clear 擦除，不会伤到层下内容
/// （显示时是原图，导出时是黑底）。[color] 为涂抹色
/// （显示半透明蓝、导出纯白）。
void _paintStrokes(
    Canvas canvas, Iterable<InpaintStroke> strokes, Size size, Color color) {
  canvas.saveLayer(Offset.zero & size, Paint());
  for (final stroke in strokes) {
    if (stroke.points.isEmpty) continue;
    final width = stroke.brushRatio * size.width;
    final paint = Paint()
      ..color = stroke.erase ? Colors.black : color
      ..blendMode = stroke.erase ? BlendMode.clear : BlendMode.srcOver
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    if (stroke.points.length == 1) {
      // 单点笔画画圆，避免零长度路径在部分后端不渲染圆头。
      paint.style = PaintingStyle.fill;
      canvas.drawCircle(_denormalize(stroke.points.first, size), width / 2,
          paint);
    } else {
      final path = Path();
      final first = _denormalize(stroke.points.first, size);
      path.moveTo(first.dx, first.dy);
      for (var i = 1; i < stroke.points.length; i++) {
        final p = _denormalize(stroke.points[i], size);
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(path, paint);
    }
  }
  canvas.restore();
}

class _MaskPainter extends CustomPainter {
  final List<InpaintStroke> strokes;
  final InpaintStroke? current;
  final int revision; // 笔画列表原地增删，靠版本号触发重绘

  const _MaskPainter({
    required this.strokes,
    required this.current,
    required this.revision,
  });

  @override
  void paint(Canvas canvas, Size size) {
    _paintStrokes(
      canvas,
      [...strokes, if (current case final c?) c],
      size,
      _blue.withOpacity(0.45),
    );
  }

  @override
  bool shouldRepaint(covariant _MaskPainter oldDelegate) =>
      oldDelegate.revision != revision;
}

/// 局部重绘蒙版编辑器全屏页。
///
/// 图片以 BoxFit.contain 完整显示，手指涂抹半透明蓝色蒙版；
/// 笔画存归一化坐标，导出时按原图尺寸（长边上限 1536 等比缩放）
/// 渲染黑底白蒙版 PNG 交给 [onGenerate]。
class InpaintPage extends StatefulWidget {
  final String imagePath;
  final String initialPrompt;
  final String costText;
  final bool isV5;
  final bool hasPreciseRefs;
  final InpaintGenerateCallback onGenerate;

  /// 生成中取消（审计 P1-2）：走主页 api 代次取消，不再锁死页面。
  final VoidCallback? onCancel;

  /// 与主页共用的重试冷却倒计时（秒），>0 时生成按钮禁用。
  final ValueListenable<int>? cooldownListenable;

  const InpaintPage({
    super.key,
    required this.imagePath,
    required this.initialPrompt,
    required this.costText,
    required this.isV5,
    required this.hasPreciseRefs,
    required this.onGenerate,
    this.onCancel,
    this.cooldownListenable,
  });

  @override
  State<InpaintPage> createState() => _InpaintPageState();
}

class _InpaintPageState extends State<InpaintPage> {
  ui.Image? _image;
  Size? _imageSize; // 原图像素尺寸
  Object? _loadError;
  bool _loading = true;

  final List<InpaintStroke> _strokes = [];
  InpaintStroke? _current;
  int? _pointer;
  Offset? _fingerLocal; // 画布坐标，用于笔刷光标圈
  Offset? _lastPointLocal;
  int _revision = 0;

  double _brushPx = 36; // 显示尺寸 px，8~80
  bool _erase = false;
  bool _generating = false;

  Rect? _displayRect; // 图片在画布中的显示矩形（contain 计算，build 时更新）
  late final TextEditingController _promptController;

  bool get _hasMask => _strokes.any((s) => !s.erase && s.points.isNotEmpty);
  bool get _drawing => _current != null;

  @override
  void initState() {
    super.initState();
    _promptController = TextEditingController(text: widget.initialPrompt);
    _loadImage();
  }

  @override
  void dispose() {
    _promptController.dispose();
    _image?.dispose();
    super.dispose();
  }

  Future<void> _loadImage() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final bytes = await File(widget.imagePath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _image?.dispose();
        _image = frame.image;
        _imageSize = Size(
            frame.image.width.toDouble(), frame.image.height.toDouble());
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e;
        _loading = false;
      });
    }
  }

  /// contain 显示矩形：等比缩放完整放入 [box]（四周留 16 边距）并居中。
  Rect _containRect(Size box, Size imageSize) {
    const margin = 16.0;
    final availW = max(0.0, box.width - margin * 2);
    final availH = max(0.0, box.height - margin * 2);
    final scale = min(availW / imageSize.width, availH / imageSize.height);
    final w = imageSize.width * scale;
    final h = imageSize.height * scale;
    return Rect.fromLTWH(
        (box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  Offset _toNormalized(Offset local, Rect rect) => Offset(
        ((local.dx - rect.left) / rect.width).clamp(0.0, 1.0).toDouble(),
        ((local.dy - rect.top) / rect.height).clamp(0.0, 1.0).toDouble(),
      );

  void _onPointerDown(PointerDownEvent event) {
    final rect = _displayRect;
    if (_pointer != null ||
        _generating ||
        rect == null ||
        !rect.contains(event.localPosition)) {
      return;
    }
    _pointer = event.pointer;
    _lastPointLocal = event.localPosition;
    setState(() {
      _fingerLocal = event.localPosition;
      _current = InpaintStroke(
        points: [_toNormalized(event.localPosition, rect)],
        // 显示笔刷 px 换算成相对图宽比例，之后与显示尺寸无关。
        brushRatio: _brushPx / rect.width,
        erase: _erase,
      );
      _revision++;
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    final rect = _displayRect;
    if (event.pointer != _pointer || _current == null || rect == null) {
      return;
    }
    final last = _lastPointLocal;
    if (last != null && (event.localPosition - last).distance < 3) {
      // 采样过密的点丢弃，笔画更平滑、导出路径更短；光标圈照常跟随。
      setState(() => _fingerLocal = event.localPosition);
      return;
    }
    _lastPointLocal = event.localPosition;
    setState(() {
      _fingerLocal = event.localPosition;
      // 移出图片范围时钳制到边缘，笔画贴边走而不是断掉。
      _current!.points.add(_toNormalized(event.localPosition, rect));
      _revision++;
    });
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _lastPointLocal = null;
    setState(() {
      _fingerLocal = null;
      if (_current != null && _current!.points.isNotEmpty) {
        _strokes.add(_current!);
      }
      _current = null;
      _revision++;
    });
  }

  void _undo() {
    if (_strokes.isEmpty || _drawing || _generating) return;
    setState(() {
      _strokes.removeLast(); // 撤销一笔（橡皮笔画同样可撤销恢复）
      _revision++;
    });
  }

  void _clear() {
    if (_strokes.isEmpty || _drawing || _generating) return;
    setState(() {
      _strokes.clear();
      _revision++;
    });
  }

  /// 按统一发送尺寸导出黑底白蒙版 PNG（审计 P1-2）：与原图缩放
  /// 副本同尺寸（像素≤110万、长边≤1536、64 倍数），不再两套口径。
  Future<(Uint8List, int, int)> _exportMaskPng() async {
    final natural = _imageSize;
    if (natural == null) throw StateError('图片尚未加载');
    final (w, h) =
        inpaintTargetSize(natural.width.round(), natural.height.round());
    final size = Size(w.toDouble(), h.toDouble());

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.black);
    _paintStrokes(canvas, _strokes, size, Colors.white);
    final picture = recorder.endRecording();
    final image = await picture.toImage(w, h);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (data == null) throw StateError('蒙版导出失败');
    return (data.buffer.asUint8List(), w, h);
  }

  bool _cancelRequested = false;

  Future<void> _generate() async {
    if (_generating || !_hasMask || _imageSize == null) return;
    setState(() {
      _generating = true;
      _cancelRequested = false;
    });
    try {
      final (maskPng, w, h) = await _exportMaskPng();
      await widget.onGenerate(maskPng, _promptController.text.trim(), w, h);
    } catch (e) {
      if (mounted) {
        // 失败文案由主页组装（扣费说明+冷却），页面原样呈现，
        // 不再只弹通用「生成失败」立刻可重发（审计 P1-2）。
        final msg = '$e'.replaceFirst('Exception: ', '');
        if (_cancelRequested || msg.contains('已取消')) {
          showErrorToast(context, '已取消局部重绘', next: '原图保留，可重新涂抹生成');
        } else {
          showErrorToast(context, msg, next: '先看账户余额再决定是否重试');
        }
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  void _cancel() {
    if (!_generating || _cancelRequested) return;
    setState(() => _cancelRequested = true);
    widget.onCancel?.call();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_generating,
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _bg,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            tooltip: '关闭',
            icon: Icon(Icons.close, color: _ink),
            onPressed:
                _generating ? null : () => Navigator.of(context).pop(),
          ),
          title: Text(
            '局部重绘',
            style: TextStyle(
                fontSize: 17, fontWeight: FontWeight.w600, color: _ink),
          ),
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              if (widget.isV5 && widget.hasPreciseRefs)
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: _orange.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, size: 18, color: _orange),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'V5 局部重绘与精确参考不兼容，生成时将不发送精确参考',
                          style: TextStyle(fontSize: 12.5, color: _ink),
                        ),
                      ),
                    ],
                  ),
                ),
              Expanded(child: _buildCanvas()),
              _buildBottomPanel(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCanvas() {
    if (_loading) {
      return Center(
        child: CircularProgressIndicator(color: _blue),
      );
    }
    if (_loadError != null || _image == null || _imageSize == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.broken_image_outlined,
                  size: 44, color: _gray),
              const SizedBox(height: 12),
              Text('图片加载失败',
                  style: TextStyle(fontSize: 15, color: _ink)),
              const SizedBox(height: 6),
              Text(
                '$_loadError',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: _gray),
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: _loadImage,
                child: Text('重试', style: TextStyle(color: _blue)),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final box = Size(constraints.maxWidth, constraints.maxHeight);
        final rect = _containRect(box, _imageSize!);
        _displayRect = rect;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerEnd,
          onPointerCancel: _onPointerEnd,
          child: Stack(
            children: [
              Positioned.fromRect(
                rect: rect,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.10),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    child: RawImage(image: _image, fit: BoxFit.fill),
                  ),
                ),
              ),
              Positioned.fromRect(
                rect: rect,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  child: CustomPaint(
                    painter: _MaskPainter(
                      strokes: _strokes,
                      current: _current,
                      revision: _revision,
                    ),
                  ),
                ),
              ),
              if (_fingerLocal != null)
                Positioned(
                  left: _fingerLocal!.dx - _brushPx / 2,
                  top: _fingerLocal!.dy - _brushPx / 2,
                  child: IgnorePointer(
                    child: Container(
                      width: _brushPx,
                      height: _brushPx,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _erase ? _gray : _blue,
                          width: 1.5,
                        ),
                        color: (_erase ? _gray : _blue).withOpacity(0.10),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBottomPanel() {
    final canGenerate = _hasMask && !_generating && _imageSize != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _buildModeToggle(),
              const Spacer(),
              _buildToolButton(
                icon: Icons.undo,
                label: '撤销',
                enabled: _strokes.isNotEmpty && !_drawing && !_generating,
                onTap: _undo,
              ),
              const SizedBox(width: 8),
              _buildToolButton(
                icon: Icons.delete_outline,
                label: '清空',
                enabled: _strokes.isNotEmpty && !_drawing && !_generating,
                onTap: _clear,
              ),
            ],
          ),
          Row(
            children: [
              Icon(Icons.brush_outlined, size: 18, color: _gray),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: _blue,
                    inactiveTrackColor: _gray.withOpacity(0.25),
                    thumbColor: Colors.white,
                    overlayColor: _blue.withOpacity(0.12),
                    trackHeight: 4,
                  ),
                  child: Slider(
                    value: _brushPx,
                    min: 8,
                    max: 80,
                    onChanged: _generating
                        ? null
                        : (v) => setState(() => _brushPx = v),
                  ),
                ),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  '${_brushPx.round()}px',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, color: _gray),
                ),
              ),
            ],
          ),
          TextField(
            controller: _promptController,
            enabled: !_generating,
            minLines: 1,
            maxLines: 3,
            style: TextStyle(fontSize: 14, color: _ink),
            decoration: InputDecoration(
              hintText: '描述要重绘成什么…',
              hintStyle: TextStyle(fontSize: 14, color: _gray),
              filled: true,
              fillColor: _card,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                borderSide: BorderSide(color: _blue, width: 1.2),
              ),
              disabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.costText,
                  style: TextStyle(fontSize: 12, color: _gray),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 168,
                height: 50,
                child: _generating
                    ? FilledButton(
                        // 生成中可取消（审计 P1-2），不再锁死等超时。
                        onPressed: _cancelRequested ? null : _cancel,
                        style: FilledButton.styleFrom(
                          backgroundColor: _orange,
                          disabledBackgroundColor: _gray.withOpacity(0.35),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.lg),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            ),
                            const SizedBox(width: 8),
                            Text(_cancelRequested ? '取消中…' : '取消生成',
                                style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white)),
                          ],
                        ),
                      )
                    : ValueListenableBuilder<int>(
                        valueListenable: widget.cooldownListenable ??
                            const _ZeroCooldown(),
                        builder: (context, cool, _) => FilledButton(
                          onPressed:
                              (canGenerate && cool <= 0) ? _generate : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: _blue,
                            disabledBackgroundColor: _gray.withOpacity(0.35),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(AppRadius.lg),
                            ),
                          ),
                          child: Text(cool > 0 ? '冷却 ${cool}s' : '生成',
                              style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white)),
                        ),
                      ),
              ),
            ],
          ),
          if (!_hasMask)
            Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                '先在图片上涂抹要重绘的区域',
                style: TextStyle(fontSize: 12, color: _gray),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildModeToggle() {
    Widget pill(String label, bool active, VoidCallback onTap) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: (_generating || _drawing) ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            color: active ? AppColors.cardSolid : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.07),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              color: active ? _ink : _gray,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(AppRadius.chip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          pill('画笔', !_erase, () => setState(() => _erase = false)),
          pill('橡皮', _erase, () => setState(() => _erase = true)),
        ],
      ),
    );
  }

  Widget _buildToolButton({
    required IconData icon,
    required String label,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onTap : null,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: enabled ? 1.0 : 0.35,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: _ink),
              const SizedBox(width: 4),
              Text(label,
                  style: TextStyle(fontSize: 13, color: _ink)),
            ],
          ),
        ),
      ),
    );
  }
}


/// 无冷却源时的常零 listenable（页面独立使用时按钮不受冷却影响）。
class _ZeroCooldown implements ValueListenable<int> {
  const _ZeroCooldown();
  @override
  int get value => 0;
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
