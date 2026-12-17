import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

// 与 main.dart 顶部常量同值，但用下划线私有命名，避免 import 后冲突。
const Color _blue = AppColors.blue;
const Color _ink = AppColors.ink;
const Color _gray = AppColors.ink2;
/// 因此横滑滚动/翻页不会误触发 scrub。
const Duration _grabDelay = Duration(milliseconds: 250);
const double _cancelMovePx = 10;
const double _tapSlopPx = 18;

/// 点按 + 长按拖动 scrub 的共享状态机。
///
/// 用原始 [Listener] 指针事件而不是 GestureDetector 手势竞技场：
/// - 点按：按下后移动不超过 [_tapSlopPx] 松手，按松手位置选中；
/// - 长按约 250ms（期间移动不超过 [_cancelMovePx]）抓起，进入 scrub：
///   指示器连续跟随手指、预览索引跨段时实时回调、手指上方浮毛玻璃气泡；
/// - 快速横滑：计时被移动取消，松手距离超限也不选中，不误触发；
/// - 拖回原项会再次回调原值（恢复）；系统取消指针同样恢复原项。
///
/// 状态全部存在 State 里，父级因 onChanged 重建（selected 变化）不会丢
/// scrub 状态；松手后短暂保留预览索引等父级 selected 追上，避免指示器
/// 先弹回旧项再滑到新项。dispose 时清理计时器与气泡 OverlayEntry。
mixin _ScrubMixin<T extends StatefulWidget> on State<T> {
  // ---- 子类几何/数据钩子 ----
  int get itemCount;
  int get selectedIndex; // -1 表示 selected 不在 items 中
  int indexAtLocalX(double x); // 已钳制到 [0, itemCount)
  String bubbleTextFor(int index);
  void emitIndex(int index);

  Timer? _grabTimer;
  Timer? _settleTimer;
  int? _pointer;
  Offset _downLocal = Offset.zero;
  Offset _fingerLocal = Offset.zero;
  Offset _fingerGlobal = Offset.zero;
  bool _scrubbing = false;
  bool _settling = false; // 已松手、等父级 selected 追上预览
  bool _movedTooFar = false;
  int? _previewIndex;
  int? _originIndex;
  int? _lastEmitted;
  OverlayEntry? _bubbleEntry;
  DateTime _lastHaptic = DateTime.fromMillisecondsSinceEpoch(0);

  bool get isScrubbing => _scrubbing;
  double get fingerLocalX => _fingerLocal.dx;

  /// 当前应显示为选中的索引：scrub/落定期间用预览，否则用 widget.selected。
  int get displayIndex =>
      (_scrubbing || _settling) && _previewIndex != null
          ? _previewIndex!
          : selectedIndex;

  void handlePointerDown(PointerDownEvent event) {
    if (_pointer != null || itemCount == 0) return;
    _settleTimer?.cancel();
    _settling = false;
    _previewIndex = null;
    _pointer = event.pointer;
    _downLocal = event.localPosition;
    _fingerLocal = event.localPosition;
    _fingerGlobal = event.position;
    _movedTooFar = false;
    _scrubbing = false;
    final sel = selectedIndex;
    _originIndex = sel >= 0 ? sel : indexAtLocalX(event.localPosition.dx);
    _lastEmitted = sel >= 0 ? sel : null;
    _grabTimer?.cancel();
    _grabTimer = Timer(_grabDelay, _grab);
  }

  void handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    _fingerLocal = event.localPosition;
    _fingerGlobal = event.position;
    if (!_scrubbing) {
      if ((event.localPosition - _downLocal).distance > _cancelMovePx) {
        _movedTooFar = true;
        _grabTimer?.cancel();
      }
      return;
    }
    final idx = indexAtLocalX(event.localPosition.dx);
    setState(() => _previewIndex = idx);
    _bubbleEntry?.markNeedsBuild();
    if (idx != _lastEmitted) {
      _haptic();
      _maybeEmit(idx);
    }
  }

  void handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    _grabTimer?.cancel();
    _fingerLocal = event.localPosition;
    _fingerGlobal = event.position;
    if (_scrubbing) {
      // 松手吸附确认：以松手位置为准（通常与最后预览一致，不重复回调）。
      _previewIndex = indexAtLocalX(event.localPosition.dx);
      _maybeEmit(_previewIndex!);
      _endScrub();
    } else if (!_movedTooFar &&
        (event.localPosition - _downLocal).distance <= _tapSlopPx) {
      emitIndex(indexAtLocalX(event.localPosition.dx));
    }
    _pointer = null;
  }

  void handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _pointer) return;
    _grabTimer?.cancel();
    if (_scrubbing) {
      // 系统取消（来电、手势被系统接管等）：恢复抓起前的原项。
      final origin = _originIndex;
      if (origin != null && origin >= 0 && origin < itemCount) {
        _previewIndex = origin;
        _maybeEmit(origin);
      }
      _endScrub();
    }
    _pointer = null;
  }

  void _grab() {
    if (_pointer == null || !mounted || itemCount == 0) return;
    setState(() {
      _scrubbing = true;
      _previewIndex = indexAtLocalX(_fingerLocal.dx);
    });
    _haptic(force: true);
    _showBubble();
    _maybeEmit(_previewIndex!);
  }

  void _endScrub() {
    _removeBubble();
    if (!mounted) return;
    setState(() {
      _scrubbing = false;
      _settling = true;
    });
    _settleTimer?.cancel();
    // 父级若忽略 onChanged，320ms 后预览失效、指示器滑回 selected，
    // 不会永久停在预览项上。
    _settleTimer = Timer(const Duration(milliseconds: 320), () {
      if (!mounted) return;
      setState(() {
        _settling = false;
        _previewIndex = null;
      });
    });
  }

  void _maybeEmit(int index) {
    if (index == _lastEmitted) return;
    _lastEmitted = index;
    emitIndex(index);
  }

  void _haptic({bool force = false}) {
    final now = DateTime.now();
    if (!force &&
        now.difference(_lastHaptic) < const Duration(milliseconds: 40)) {
      return;
    }
    _lastHaptic = now;
    HapticFeedback.selectionClick();
  }

  // ---- 毛玻璃气泡（Overlay，抓起时插入、松手/dispose 时移除） ----

  void _showBubble() {
    _removeBubble();
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    _bubbleEntry = OverlayEntry(builder: _buildBubble);
    overlay.insert(_bubbleEntry!);
  }

  void _removeBubble() {
    _bubbleEntry?.remove();
    _bubbleEntry = null;
  }

  Widget _buildBubble(BuildContext overlayContext) {
    final idx = _previewIndex ?? selectedIndex;
    final text =
        (idx >= 0 && idx < itemCount) ? bubbleTextFor(idx) : '';
    const style =
        TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: _ink);
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final bubbleW = painter.width + 28;
    final bubbleH = painter.height + 14;
    final screen = MediaQuery.sizeOf(overlayContext);

    // 组件在屏幕上的位置：气泡浮在其上方，水平跟随手指并钳制在屏内。
    final box = context.findRenderObject() as RenderBox?;
    final rect = (box != null && box.hasSize)
        ? box.localToGlobal(Offset.zero) & box.size
        : Rect.fromLTWH(_fingerGlobal.dx, _fingerGlobal.dy, 0, 0);
    final half = bubbleW / 2;
    final centerX = min(max(_fingerGlobal.dx, half + 8),
        max(half + 8, screen.width - half - 8));
    var top = rect.top - 14 - bubbleH;
    if (top < 8) top = rect.bottom + 14; // 上方没空间则翻到下方

    return Positioned(
      left: centerX - half,
      top: top,
      child: IgnorePointer(
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: AppColors.blue.withOpacity(0.16),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.88, end: 1),
            duration: const Duration(milliseconds: 200),
            curve: AppMotion.fluidSpring,
            builder: (context, scale, child) =>
                Transform.scale(scale: scale, child: child),
            child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                color: Colors.white.withOpacity(0.72),
                child: Text(text, style: style),
              ),
            ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (itemCount == 0) {
      _grabTimer?.cancel();
      if (_scrubbing) {
        _removeBubble();
        _scrubbing = false;
        _settling = false;
        _previewIndex = null;
        _pointer = null;
      }
      return;
    }
    if (_previewIndex != null && _previewIndex! >= itemCount) {
      _previewIndex = itemCount - 1;
    }
    if (_originIndex != null && _originIndex! >= itemCount) {
      _originIndex = itemCount - 1;
    }
  }

  @override
  void dispose() {
    _grabTimer?.cancel();
    _settleTimer?.cancel();
    _removeBubble();
    super.dispose();
  }
}

/// 等宽分段选择器：点按切换，长按抓起后横向拖动 scrub。
///
/// 视觉与 main.dart 的 _tabBar 一致：高 [height]、内边距 3、圆角 12、
/// _card 底、白色指示器圆角 9 带轻阴影。scrub 时指示器连续跟随手指，
/// 预览索引在跨过相邻分段边界（两段中心的中点）时实时回调 [onChanged]，
/// 非当前项变淡，手指上方浮毛玻璃气泡显示当前 label。
class DragSegmented<T> extends StatefulWidget {
  final List<(T value, String label)> items;
  final T selected;
  final ValueChanged<T> onChanged;
  final double height;

  const DragSegmented({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.height = 38,
  });

  @override
  State<DragSegmented<T>> createState() => _DragSegmentedState<T>();
}

class _DragSegmentedState<T> extends State<DragSegmented<T>>
    with _ScrubMixin<DragSegmented<T>> {
  static const double _pad = 3;

  @override
  int get itemCount => widget.items.length;

  @override
  int get selectedIndex =>
      widget.items.indexWhere((e) => e.$1 == widget.selected);

  @override
  int indexAtLocalX(double x) {
    final n = itemCount;
    if (n == 0) return 0;
    final box = context.findRenderObject() as RenderBox?;
    final width = (box != null && box.hasSize) ? box.size.width : 0.0;
    final segW = (width - _pad * 2) / n;
    if (segW <= 0) return 0;
    return min(n - 1, max(0, ((x - _pad) / segW).floor()));
  }

  @override
  String bubbleTextFor(int index) => widget.items[index].$2;

  @override
  void emitIndex(int index) => widget.onChanged(widget.items[index].$1);

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return SizedBox(height: widget.height);
    final display = displayIndex;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: handlePointerDown,
      onPointerMove: handlePointerMove,
      onPointerUp: handlePointerUp,
      onPointerCancel: handlePointerCancel,
      child: Container(
        height: widget.height,
        padding: const EdgeInsets.all(_pad),
        decoration: BoxDecoration(
          color: AppColors.fill,
          borderRadius: BorderRadius.circular(12),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final segW = constraints.maxWidth / items.length;
            final double indicatorLeft;
            if (isScrubbing) {
              // 指示器中心跟随手指，钳制在轨道内。
              indicatorLeft = min(
                max(fingerLocalX - _pad - segW / 2, 0.0),
                constraints.maxWidth - segW,
              );
            } else {
              indicatorLeft = segW * max(display, 0);
            }
            return Stack(
              children: [
                if (display >= 0)
                  AnimatedPositioned(
                    duration: isScrubbing
                        ? Duration.zero
                        : const Duration(milliseconds: 300),
                    curve: AppMotion.fluidSpring,
                    left: indicatorLeft,
                    top: 0,
                    bottom: 0,
                    width: segW,
                    child: AnimatedScale(
                      scale: isScrubbing ? 1.06 : 1,
                      duration: const Duration(milliseconds: 180),
                      curve: AppMotion.fluidSpring,
                      child: Container(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: [
                          BoxShadow(
                            color: isScrubbing
                                ? AppColors.blue.withOpacity(0.22)
                                : Colors.black.withOpacity(0.07),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    for (var i = 0; i < items.length; i++)
                      Expanded(
                        child: Center(
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 150),
                            opacity:
                                isScrubbing && i != display ? 0.4 : 1.0,
                            child: Text(
                              items[i].$2,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: i == display
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: i == display ? _ink : _gray,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 不等宽胶囊行选择器（补全分类：全部/角色/画师/版权/常规/元数据）。
///
/// 视觉与 main.dart 的 _categoryRow 一致：行高 27、胶囊圆角 14、间距 6、
/// 选中浅蓝底（_blue 14%）、可选彩色圆点、label 后跟命中数。
/// 点按切换；长按抓起后横向拖动 scrub：浅蓝高亮在胶囊间连续滑动变形，
/// 预览按最近胶囊中心判定并实时回调，气泡显示「label · 命中数」。
/// 内容超宽时可横向滚动，scrub 期间锁定滚动防止内容在手指下漂移。
class DragChips<T> extends StatefulWidget {
  final List<(T value, String label, int count, Color? dotColor)> items;
  final T selected;
  final ValueChanged<T> onChanged;

  const DragChips({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
  });

  @override
  State<DragChips<T>> createState() => _DragChipsState<T>();
}

class _DragChipsState<T> extends State<DragChips<T>>
    with _ScrubMixin<DragChips<T>> {
  static const double _rowHeight = 27;
  static const double _gap = 3;

  final GlobalKey _contentKey = GlobalKey();
  List<GlobalKey> _chipKeys = const [];
  List<Rect?> _rects = const []; // 各胶囊在内容坐标系中的位置，布局后测量
  bool _measureScheduled = false;

  @override
  void initState() {
    super.initState();
    _syncKeys();
  }

  @override
  void didUpdateWidget(covariant DragChips<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _syncKeys();
      _rects = const [];
    }
  }

  void _syncKeys() {
    _chipKeys = [for (var i = 0; i < widget.items.length; i++) GlobalKey()];
  }

  @override
  int get itemCount => widget.items.length;

  @override
  int get selectedIndex =>
      widget.items.indexWhere((e) => e.$1 == widget.selected);

  bool get _rectsReady =>
      _rects.length == itemCount && _rects.every((r) => r != null);

  @override
  int indexAtLocalX(double x) {
    final n = itemCount;
    if (n == 0) return 0;
    if (_rectsReady) {
      // 最近中心判定：跨过相邻胶囊中心的中点即切换预览。
      var best = 0;
      var bestDist = double.infinity;
      for (var i = 0; i < n; i++) {
        final dist = (x - _rects[i]!.center.dx).abs();
        if (dist < bestDist) {
          bestDist = dist;
          best = i;
        }
      }
      return best;
    }
    // 尚未测量的第一帧兜底：按内容宽度等分估算。
    final box =
        _contentKey.currentContext?.findRenderObject() as RenderBox?;
    final width = (box != null && box.hasSize) ? box.size.width : 0.0;
    if (width <= 0) return 0;
    return min(n - 1, max(0, (x / width * n).floor()));
  }

  @override
  String bubbleTextFor(int index) {
    final item = widget.items[index];
    return '${item.$2} · ${item.$3}';
  }

  @override
  void emitIndex(int index) => widget.onChanged(widget.items[index].$1);

  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (mounted) _measure();
    });
  }

  void _measure() {
    final contentBox =
        _contentKey.currentContext?.findRenderObject() as RenderBox?;
    if (contentBox == null || !contentBox.hasSize) return;
    final rects = <Rect?>[];
    for (final key in _chipKeys) {
      final box = key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) {
        rects.add(null);
      } else {
        final topLeft =
            contentBox.globalToLocal(box.localToGlobal(Offset.zero));
        rects.add(topLeft & box.size);
      }
    }
    var changed = rects.length != _rects.length;
    if (!changed) {
      for (var i = 0; i < rects.length; i++) {
        if (rects[i] != _rects[i]) {
          changed = true;
          break;
        }
      }
    }
    if (changed) setState(() => _rects = rects);
  }

  /// scrub 时高亮矩形在相邻胶囊间按手指位置插值，连续滑动变形。
  Rect? _highlightRect(int display) {
    if (!_rectsReady || display < 0) return null;
    if (!isScrubbing) return _rects[display];
    final x = fingerLocalX;
    if (x <= _rects.first!.center.dx) return _rects.first;
    if (x >= _rects.last!.center.dx) return _rects.last;
    for (var i = 0; i < _rects.length - 1; i++) {
      final a = _rects[i]!;
      final b = _rects[i + 1]!;
      if (x >= a.center.dx && x < b.center.dx) {
        final t = (x - a.center.dx) / (b.center.dx - a.center.dx);
        return Rect.lerp(a, b, t);
      }
    }
    return _rects[display];
  }

  Widget _chipContent(int i, {required bool dimmed}) {
    final item = widget.items[i];
    final active = i == displayIndex;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 150),
      opacity: dimmed ? 0.4 : 1.0,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (item.$4 != null) ...[
            Container(
              width: 5.5,
              height: 5.5,
              decoration:
                  BoxDecoration(color: item.$4, shape: BoxShape.circle),
            ),
            const SizedBox(width: 3),
          ],
          Text(
            item.$2,
            style: TextStyle(
              fontSize: 11,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: item.$3 == 0 && !active
                  ? _gray.withOpacity(0.55)
                  : active
                      ? _blue
                      : _gray,
            ),
          ),
          const SizedBox(width: 3),
          Text('${item.$3}',
              style: const TextStyle(fontSize: 9, color: AppColors.ink3)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox(height: _rowHeight);
    _scheduleMeasure();
    final display = displayIndex;
    final highlight = _highlightRect(display);

    // 三层同构 Row：胶囊底色（带 key 供测量）/ 滑动高亮 / 文字。
    // 高亮压在底色之上、文字之下，scrub 时能连续滑过相邻胶囊。
    List<Widget> rowChildren(Widget Function(int i) builder) => [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: _gap),
            builder(i),
          ],
        ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: isScrubbing
          ? const NeverScrollableScrollPhysics()
          : const ClampingScrollPhysics(),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: handlePointerDown,
        onPointerMove: handlePointerMove,
        onPointerUp: handlePointerUp,
        onPointerCancel: handlePointerCancel,
        child: SizedBox(
          key: _contentKey,
          height: _rowHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: rowChildren(
                  (i) => Container(
                    key: _chipKeys[i],
                    height: _rowHeight,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      // 高亮未测量出来前，选中胶囊直接用浅蓝底兜底。
                      color: highlight == null && i == display
                          ? _blue.withOpacity(0.12)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Opacity(
                      opacity: 0,
                      child: _chipContent(i, dimmed: false),
                    ),
                  ),
                ),
              ),
              if (highlight != null)
                AnimatedPositioned(
                  duration: isScrubbing
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  curve: AppMotion.fluidSpring,
                  left: highlight.left,
                  top: highlight.top,
                  width: highlight.width,
                  height: highlight.height,
                  child: Container(
                    decoration: BoxDecoration(
                      color: _blue.withOpacity(0.12),
                      border: Border.all(color: _blue.withOpacity(0.32)),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: rowChildren(
                  (i) => Container(
                    height: _rowHeight,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    alignment: Alignment.center,
                    child: _chipContent(i,
                        dimmed: isScrubbing && i != display),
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
