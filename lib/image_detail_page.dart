part of 'main.dart';

// 由 main.dart 机械拆分（P1 降回归风险），与主页共享私有符号。
// 2026-12-22 画廊审计 P0+P1：图片区吃满高度、信息卡改可上滑底部抽屉
// （默认只露标题+参数+操作行）、双指捏合/双击 2.2x 缩放（缩放锁翻页，
// 原始指针实现绕开手势竞技场，与灵感图库详情同款）、全屏按钮、
// 操作行收敛为高频 4 项+更多（再生成/图生图进更多，置灰给原因）、
// 提示词正面/负面/角色分段切换+权重高亮+抽屉内独立滚动、Hero 转场。

class ImageDetailPage extends StatefulWidget {
  final List<GenImage> images;
  final int initialIndex;
  final VoidCallback onChanged;
  // 收藏小变更专用：防抖合并落盘（审计 P1-4），为空回退 onChanged
  final VoidCallback? onFavoriteChanged;
  final void Function(GenImage img) onReuse;
  final void Function(GenImage img) onRegenerate;
  final void Function(GenImage img) onImg2Img;
  final void Function(GenImage img) onUpscale;
  final void Function(GenImage img) onInpaint;
  final void Function(GenImage img) onDelete;
  const ImageDetailPage({
    super.key,
    required this.images,
    required this.initialIndex,
    required this.onChanged,
    this.onFavoriteChanged,
    required this.onReuse,
    required this.onRegenerate,
    required this.onImg2Img,
    required this.onUpscale,
    required this.onInpaint,
    required this.onDelete,
  });
  @override
  State<ImageDetailPage> createState() => _ImageDetailPageState();
}

class _ImageDetailPageState extends State<ImageDetailPage> {
  late int _index = widget.initialIndex;
  late final PageController _page =
      PageController(initialPage: widget.initialIndex);
  bool _sheetExpanded = false;
  bool _fullscreen = false;
  int _promptTab = 0;

  // 缩放：原始指针手动算（InteractiveViewer 手势会被 PageView 抢竞技场，
  // 灵感图库已验证此路）；第二根手指落下即锁翻页。
  final TransformationController _zoom = TransformationController();
  bool _zoomed = false;
  final Map<int, Offset> _pointers = {};
  double _pinchStartDist = 0;
  Offset _pinchStartFocal = Offset.zero;
  Matrix4 _pinchStartMatrix = Matrix4.identity();
  Offset? _panLast;
  Offset _doubleTapPos = Offset.zero;
  Size _zoomViewport = Size.zero;
  // 当前页图片盒在页面区内的偏移：指针坐标换算到图片盒坐标系再算矩阵
  Offset _zoomChildOffset = Offset.zero;

  Offset _toChild(Offset local) => local - _zoomChildOffset;

  GenImage get img => widget.images[_index.clamp(0, widget.images.length - 1)];

  @override
  void dispose() {
    _page.dispose();
    _zoom.dispose();
    super.dispose();
  }

  String _dateText(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.month}月${d.day}日 ${two(d.hour)}:${two(d.minute)}';
  }

  // ---------- 缩放 ----------

  void _setZoomed(bool z) {
    if (z != _zoomed && mounted) setState(() => _zoomed = z);
  }

  void _resetZoom() {
    _zoom.value = Matrix4.identity();
    _setZoomed(false);
  }

  void _clampZoom() {
    final m = _zoom.value;
    final scale = m.getMaxScaleOnAxis();
    if (!scale.isFinite || scale <= 0) {
      _resetZoom();
      return;
    }
    final w = _zoomViewport.width, h = _zoomViewport.height;
    if (w <= 0 || h <= 0) return;
    final tx = m.storage[12].clamp(-(w * (scale - 1)) - 80, 80.0);
    final ty = m.storage[13].clamp(-(h * (scale - 1)) - 80, 80.0);
    _zoom.value = Matrix4.identity()
      ..translate(tx, ty)
      ..scale(scale);
    _setZoomed(scale > 1.02);
  }

  void _onPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = _toChild(e.localPosition);
    if (_pointers.length == 2) {
      final pts = _pointers.values.toList();
      _pinchStartDist = (pts[0] - pts[1]).distance;
      _pinchStartFocal = (pts[0] + pts[1]) / 2;
      _pinchStartMatrix = _zoom.value.clone();
      _panLast = null;
      _setZoomed(true); // 立即锁定 PageView 翻页
    } else if (_pointers.length == 1 && _zoomed) {
      _panLast = e.localPosition;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = _toChild(e.localPosition);
    if (_pointers.length >= 2 && _pinchStartDist > 0) {
      final pts = _pointers.values.take(2).toList();
      final dist = (pts[0] - pts[1]).distance;
      final focal = (pts[0] + pts[1]) / 2;
      final startScale = _pinchStartMatrix.getMaxScaleOnAxis();
      var target = startScale * dist / _pinchStartDist;
      target = target.clamp(1.0, 4.0);
      final ratio = target / startScale;
      _zoom.value = Matrix4.identity()
        ..translate(focal.dx, focal.dy)
        ..scale(ratio)
        ..translate(-_pinchStartFocal.dx, -_pinchStartFocal.dy)
        ..multiply(_pinchStartMatrix);
    } else if (_pointers.length == 1 && _zoomed && _panLast != null) {
      final delta = e.localPosition - _panLast!;
      _panLast = e.localPosition;
      final m = _zoom.value.clone();
      m.storage[12] += delta.dx;
      m.storage[13] += delta.dy;
      _zoom.value = m;
    }
  }

  void _onPointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length == 1 && _zoomed) {
      _panLast = _pointers.values.first;
    }
    if (_pointers.isEmpty) {
      _panLast = null;
      final scale = _zoom.value.getMaxScaleOnAxis();
      if (!scale.isFinite || scale <= 1.02) {
        _resetZoom();
      } else {
        _clampZoom();
      }
    }
  }

  void _onDoubleTap() {
    if (_zoomed) {
      _resetZoom();
    } else {
      const scale = 2.2;
      final t = _toChild(_doubleTapPos);
      _zoom.value = Matrix4.identity()
        ..translate(-t.dx * (scale - 1), -t.dy * (scale - 1))
        ..scale(scale);
      _setZoomed(true);
      _clampZoom();
    }
  }

  // ---------- 操作行 / 更多 ----------

  Widget _action(IconData icon, String label, VoidCallback? onTap,
      {bool active = false, String? disabledReason}) {
    final disabled = onTap == null;
    return Expanded(
      child: Semantics(
        button: true,
        label: disabled && disabledReason != null
            ? '$label（$disabledReason）'
            : label,
        child: GestureDetector(
          // 置灰也给点按反馈说明原因，不做哑按钮
          onTap: disabled
              ? (disabledReason == null
                  ? null
                  : () => showTopToast(context, disabledReason))
              : onTap,
          behavior: HitTestBehavior.opaque,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon,
                size: 23,
                color: disabled
                    ? kGray.withValues(alpha: 0.4)
                    : active
                        ? kBlue
                        : kInk),
            const SizedBox(height: 4),
            Text(label,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: disabled
                        ? kGray.withValues(alpha: 0.4)
                        : active
                            ? kBlue
                            : kInk)),
          ]),
        ),
      ),
    );
  }

  void _openCompare(GenImage im) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ComparePage(
          originalPath: im.sourcePath,
          upscaledPath: im.path,
          scaleLabel: im.scaleLabel.isEmpty ? '' : im.scaleLabel,
          aspectRatio: im.height > 0 ? (im.width / im.height) : 832 / 1216,
          onSave: () async {
            try {
              await SaveExport.saveToGallery(im.path,
                  format: SettingsStore.instance.settings.exportFormat,
                  quality: SettingsStore.instance.settings.exportQuality);
              if (mounted) showTopToast(context, '已保存到相册');
            } catch (e) {
              if (mounted)
                showErrorToast(context, '保存失败：$e', next: '检查存储空间后重试');
            }
          },
          onExport: () async {
            try {
              final done = await SaveExport.exportFile(im.path,
                  format: SettingsStore.instance.settings.exportFormat,
                  quality: SettingsStore.instance.settings.exportQuality);
              if (mounted && done) showTopToast(context, '已导出');
            } catch (e) {
              if (mounted)
                showErrorToast(context, '导出失败：$e', next: '检查存储空间后重试');
            }
          },
        ),
      ),
    );
  }

  Widget _menuRow(BuildContext context, IconData icon, String label,
      {String? subtitle,
      Color? color,
      String? disabledReason,
      required VoidCallback onTap}) {
    final disabled = disabledReason != null;
    return Opacity(
      opacity: disabled ? 0.45 : 1,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        minTileHeight: 48,
        leading: Icon(icon, color: color ?? kBlue),
        title:
            Text(label, style: color == null ? null : TextStyle(color: color)),
        subtitle: (subtitle ?? disabledReason) == null
            ? null
            : Text(subtitle ?? disabledReason!),
        onTap: disabled
            ? () {
                Navigator.pop(context);
                showTopToast(this.context, disabledReason);
              }
            : onTap,
      ),
    );
  }

  Future<void> _moreMenu() async {
    final im = img;
    final isSr = im.kind == '超分';
    const srReason = '超分副本不带完整生成参数，请对原图操作';
    await showFrostedPanel<void>(
      context,
      maxHeightFactor: 0.62,
      dragToClose: true,
      opaque: true,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              _menuRow(context, Icons.refresh, '再生成',
                  disabledReason: isSr ? srReason : null, onTap: () {
                Navigator.pop(context);
                widget.onRegenerate(im);
              }),
              _menuRow(context, Icons.photo_library_outlined, '图生图', onTap: () {
                Navigator.pop(context);
                widget.onImg2Img(im);
              }),
              _menuRow(context, Icons.brush_outlined, '局部重绘', onTap: () {
                Navigator.pop(context);
                widget.onInpaint(im);
              }),
              if (isSr && im.sourcePath.isNotEmpty)
                _menuRow(context, Icons.compare, '对比原图',
                    subtitle: '原图 / 超分 ${im.scaleLabel} 拖线对比', onTap: () {
                  Navigator.pop(context);
                  _openCompare(im);
                }),
              _menuRow(context, Icons.copy_outlined, '复制提示词', onTap: () {
                Navigator.pop(context);
                Clipboard.setData(ClipboardData(text: im.prompt));
                showTopToast(this.context, '提示词已复制');
              }),
              _menuRow(context, Icons.casino_outlined, '复制种子', onTap: () {
                Navigator.pop(context);
                Clipboard.setData(ClipboardData(text: '${im.seed}'));
                showTopToast(this.context, '种子已复制');
              }),
              _menuRow(context, Icons.ios_share_outlined, '分享',
                  onTap: () async {
                Navigator.pop(context);
                await SharePlus.instance
                    .share(ShareParams(files: [XFile(im.path)], text: '水苍玉图片'));
              }),
              _menuRow(context, Icons.folder_open_outlined, '导出到…',
                  subtitle: '在文件管理器选择保存位置', onTap: () async {
                Navigator.pop(context);
                try {
                  final done = await SaveExport.exportFile(im.path,
                      format: SettingsStore.instance.settings.exportFormat,
                      quality: SettingsStore.instance.settings.exportQuality);
                  if (mounted && done) showTopToast(this.context, '已导出');
                } catch (e) {
                  if (mounted) {
                    showErrorToast(this.context, '导出失败：$e', next: '检查存储空间后重试');
                  }
                }
              }),
              _menuRow(context, Icons.delete_outline, '删除图片',
                  color: AppColors.red, onTap: () async {
                Navigator.pop(context);
                final ok = await showDialog<bool>(
                  context: this.context,
                  builder: (context) => AlertDialog(
                    title: const Text('删除这张图片？'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const Text('删除')),
                    ],
                  ),
                );
                if (ok == true && mounted) {
                  widget.onDelete(im);
                  if (widget.images.length <= 1) {
                    Navigator.pop(this.context);
                  } else {
                    _resetZoom();
                    setState(() {
                      widget.images.remove(im);
                      _index = _index.clamp(0, widget.images.length - 1);
                    });
                  }
                }
              }),
            ]),
          ),
        ),
      ),
    );
  }

  // ---------- 提示词（权重高亮 + 分段） ----------

  /// 与主页提示词面板一致的权重高亮：正权重蓝、负权重红棕、{{}}/[[ ]] 紫。
  TextSpan _highlightedPrompt(String text, TextStyle base) {
    final spans = <TextSpan>[];
    var last = 0;
    for (final m in _weightPattern.allMatches(text)) {
      if (m.start > last) {
        spans.add(TextSpan(text: text.substring(last, m.start)));
      }
      final seg = m.group(0)!;
      final isWeight = m.group(1) != null;
      final isNegative = isWeight && seg.startsWith('-');
      spans.add(TextSpan(
        text: seg,
        style: TextStyle(
          color: isNegative
              ? AppColors.rust
              : isWeight
                  ? kBlueDark
                  : AppColors.purple,
          fontWeight: FontWeight.w600,
          backgroundColor: (isNegative
                  ? AppColors.rust
                  : isWeight
                      ? AppColors.blue
                      : AppColors.purpleSoft)
              .withValues(alpha: 0.16),
        ),
      ));
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    return TextSpan(style: base, children: spans);
  }

  Widget _copyablePrompt(String label, String text, {Color? labelColor}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text('$label · 长按可选择复制',
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: labelColor ?? kGray)),
        const Spacer(),
        GestureDetector(
          onTap: () {
            Clipboard.setData(ClipboardData(text: text));
            showTopToast(context, '$label已复制');
          },
          behavior: HitTestBehavior.opaque,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: kBlue.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.copy_outlined, size: 13, color: kBlue),
              const SizedBox(width: 4),
              Text('复制整段',
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w600, color: kBlue)),
            ]),
          ),
        ),
      ]),
      const SizedBox(height: 6),
      TextSelectionTheme(
        data: TextSelectionThemeData(
          selectionColor: kBlue.withValues(alpha: 0.25),
          cursorColor: kBlue,
          selectionHandleColor: kBlue,
        ),
        child: SelectableText.rich(
          _highlightedPrompt(
              text,
              TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13.5,
                  height: 1.6,
                  color: kInk)),
        ),
      ),
    ]);
  }

  /// 超分擦除图：回读文件实际元数据，与本地原图提示词分段区分。
  Widget _strippedMetaSection(GenImage im) {
    return FutureBuilder(
      future: MetadataGuard.readDisplay(im.path),
      builder: (context, snap) {
        final data = snap.data;
        if (snap.connectionState != ConnectionState.done) {
          return Text('正在回读擦除后元数据…',
              style: TextStyle(fontSize: 13, color: kGray));
        }
        if (data == null) {
          return Text('已擦除 · 无法回读元数据（非 PNG）',
              style: TextStyle(fontSize: 13, color: kGray));
        }
        if (!data.hasMeta) {
          return Text('已擦除 · 无提示词元数据（正面/负面均已擦净）',
              style: TextStyle(fontSize: 13, color: kGray));
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('擦除后显示（自定义元数据）',
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600, color: kBlue)),
          const SizedBox(height: 6),
          if (data.positive.isEmpty)
            Text('正面：（空）', style: TextStyle(fontSize: 13, color: kGray))
          else
            _copyablePrompt('正面', data.positive, labelColor: kBlue),
          if (data.negative.isNotEmpty) ...[
            const SizedBox(height: 10),
            _copyablePrompt('负面', data.negative, labelColor: kBlue),
          ],
        ]);
      },
    );
  }

  /// 提示词分段：(标签, 文本)；文本 null = 擦除后元数据特殊段。
  List<(String, String?)> _promptTabs(GenImage im) {
    if (im.kind == '超分' && im.stripped) {
      return [
        ('擦除后', null),
        if (im.prompt.isNotEmpty) ('原图正面', im.prompt),
        if (im.uc.isNotEmpty) ('原图负面', im.uc),
        if (im.charPrompt.isNotEmpty) ('角色', im.charPrompt),
      ];
    }
    return [
      ('正面', im.prompt.isEmpty ? '无提示词元数据（外部图片）' : im.prompt),
      if (im.uc.isNotEmpty) ('负面', im.uc),
      if (im.charPrompt.isNotEmpty) ('角色', im.charPrompt),
    ];
  }

  Widget _promptSection(GenImage im) {
    final tabs = _promptTabs(im);
    final tab = _promptTab.clamp(0, tabs.length - 1);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // 分段标签切换代替纵向堆叠
      Row(children: [
        for (var i = 0; i < tabs.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Pressable(
              semanticLabel: '${tabs[i].$1}提示词',
              onTap: () => setState(() => _promptTab = i),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                decoration: BoxDecoration(
                  color:
                      i == tab ? kBlue.withValues(alpha: 0.12) : AppColors.fill,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                      color: i == tab
                          ? kBlue.withValues(alpha: 0.35)
                          : Colors.transparent),
                ),
                child: Text(tabs[i].$1,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            i == tab ? FontWeight.w600 : FontWeight.w500,
                        color: i == tab ? kBlue : kGray)),
              ),
            ),
          ),
      ]),
      const SizedBox(height: 10),
      // 抽屉内独立滚动：长提示词不再撑满整卡顶走操作行
      Expanded(
        child: SingleChildScrollView(
          child: tabs[tab].$2 == null
              ? _strippedMetaSection(im)
              : _copyablePrompt(tabs[tab].$1, tabs[tab].$2!),
        ),
      ),
    ]);
  }

  // ---------- 底部抽屉 ----------

  Widget _bottomSheet(GenImage im) {
    final media = MediaQuery.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(
        color: AppColors.capsule,
        borderRadius: BorderRadius.circular(AppRadius.panel),
        boxShadow: AppShadow.md,
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: AppMotion.ease,
        height: _sheetExpanded ? media.size.height * 0.52 : null,
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // 手柄+标题区：点按或上下拖展开/收起抽屉
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _sheetExpanded = !_sheetExpanded),
            onVerticalDragUpdate: (d) {
              if (d.delta.dy < -6 && !_sheetExpanded) {
                setState(() => _sheetExpanded = true);
              } else if (d.delta.dy > 6 && _sheetExpanded) {
                setState(() => _sheetExpanded = false);
              }
            },
            child: Column(children: [
              Container(
                width: 38,
                height: 4.5,
                decoration: BoxDecoration(
                  color: AppColors.separator,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: Text(im.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4)),
                ),
                Text(_dateText(im.createdAt),
                    style: TextStyle(fontSize: 13, color: kGray)),
                const SizedBox(width: 4),
                Icon(_sheetExpanded ? Icons.expand_more : Icons.expand_less,
                    size: 20, color: kGray),
              ]),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${im.modelLabel} · ${im.width}×${im.height} · ${im.steps} 步 · CFG ${im.cfg.toStringAsFixed(1)} · seed ${im.seed}'
                  '${im.kind == '超分' ? ' · 超分 ${im.scaleLabel}${im.stripped ? ' · 已擦除' : ''}' : ''}'
                  '${im.refCount > 0 ? ' · 参考 ×${im.refCount}' : ''}'
                  '${_sheetExpanded ? '' : ' · 上滑看提示词'}',
                  maxLines: _sheetExpanded ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12.5,
                      height: 1.5,
                      color: kGray),
                ),
              ),
            ]),
          ),
          if (_sheetExpanded) ...[
            const SizedBox(height: 12),
            Expanded(child: _promptSection(im)),
          ],
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Divider(height: 1, color: AppColors.line),
          ),
          // 高频 4 项常驻 + 更多（再生成/图生图/重绘/分享/导出/删除进更多）
          Row(children: [
            _action(im.favorite ? Icons.favorite : Icons.favorite_border,
                im.favorite ? '已收藏' : '收藏', () {
              setState(() => im.favorite = !im.favorite);
              (widget.onFavoriteChanged ?? widget.onChanged)();
            }, active: im.favorite),
            _action(Icons.edit_outlined, '复用',
                im.kind == '超分' ? null : () => widget.onReuse(im),
                disabledReason: im.kind == '超分' ? '超分副本不带完整生成参数，请对原图复用' : null),
            _action(Icons.open_in_full, '超分', () => widget.onUpscale(im)),
            _action(Icons.download_outlined, '保存', () async {
              try {
                await SaveExport.saveToGallery(im.path,
                    format: SettingsStore.instance.settings.exportFormat,
                    quality: SettingsStore.instance.settings.exportQuality);
                if (mounted) showTopToast(context, '已保存到相册');
              } catch (e) {
                if (mounted) {
                  showErrorToast(context, '保存失败：$e', next: '检查存储空间后重试');
                }
              }
            }),
            _action(Icons.more_horiz, '更多', _moreMenu),
          ]),
        ]),
      ),
    );
  }

  Widget _roundBtn(IconData icon, String tooltip, VoidCallback onTap) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.badge,
            shape: BoxShape.circle,
            boxShadow: AppShadow.sm,
          ),
          child: Icon(icon, size: 24, color: kInk),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final im = img;
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          if (!_fullscreen)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Row(children: [
                _roundBtn(Icons.chevron_left, '返回', () {
                  _resetZoom();
                  Navigator.pop(context);
                }),
                Expanded(
                  child: Text('${_index + 1} / ${widget.images.length}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: kGray)),
                ),
                _roundBtn(Icons.fullscreen, '全屏看图', () {
                  setState(() => _fullscreen = true);
                }),
              ]),
            ),
          Expanded(
            child: Stack(children: [
              Listener(
                onPointerDown: _onPointerDown,
                onPointerMove: _onPointerMove,
                onPointerUp: _onPointerUp,
                onPointerCancel: _onPointerUp,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
                  onDoubleTap: _onDoubleTap,
                  child: PageView.builder(
                    controller: _page,
                    // PageView 无 cacheExtent 参数（CI Flutter 版本不支持），
                    // 靠 allowImplicitScrolling 默认 false 不预建邻页
                    // 缩放时锁翻页，单指拖动平移图片
                    physics: _zoomed
                        ? const NeverScrollableScrollPhysics()
                        : const PageScrollPhysics(),
                    itemCount: widget.images.length,
                    onPageChanged: (i) => setState(() {
                      _index = i;
                      _promptTab = 0;
                      _zoom.value = Matrix4.identity();
                      _zoomed = false;
                    }),
                    itemBuilder: (context, i) {
                      final e = widget.images[i];
                      // 按真实宽高比完整显示：横图横排、竖图竖排，不裁切
                      final aspect =
                          e.height > 0 ? e.width / e.height : 832 / 1216;
                      return LayoutBuilder(builder: (c, cons) {
                        final availW = cons.maxWidth - (_fullscreen ? 0 : 24);
                        final availH = cons.maxHeight - (_fullscreen ? 0 : 16);
                        var w = availW;
                        var h = w / aspect;
                        if (h > availH) {
                          h = availH;
                          w = h * aspect;
                        }
                        if (i == _index) {
                          _zoomViewport = Size(w, h);
                          _zoomChildOffset = Offset((cons.maxWidth - w) / 2,
                              (cons.maxHeight - h) / 2);
                        }
                        final imageBox = Container(
                          width: w,
                          height: h,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                                _fullscreen ? 0 : AppRadius.float),
                            boxShadow: _fullscreen ? null : AppShadow.md,
                            color: AppColors.fillSolid,
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                                _fullscreen ? 0 : AppRadius.float),
                            child: Image.file(File(e.path),
                                fit: BoxFit.cover,
                                // 解码宽按显示宽×DPR（审计 P1-9）：
                                // 固定 1200 在 390pt@3x 已超显示所需，
                                // 大图挤出画廊缩略图缓存
                                cacheWidth:
                                    (w * MediaQuery.devicePixelRatioOf(context))
                                        .round()
                                        .clamp(720, 1200),
                                gaplessPlayback: true,
                                errorBuilder: (c, err, s) => Container(
                                      color: AppColors.fillSolid,
                                      child: Icon(Icons.broken_image_outlined,
                                          color: kGray, size: 36),
                                    )),
                          ),
                        );
                        return Center(
                          child: InteractiveViewer(
                            transformationController: _zoom,
                            // 手势由外层原始指针接管（绕竞技场），
                            // InteractiveViewer 只负责应用变换矩阵
                            panEnabled: false,
                            scaleEnabled: false,
                            minScale: 1,
                            maxScale: 4,
                            boundaryMargin: const EdgeInsets.all(80),
                            child: _zoomed
                                ? imageBox
                                : Hero(
                                    tag: 'gallery:$i:${e.path}',
                                    createRectTween: galleryHeroRectTween,
                                    flightShuttleBuilder: galleryHeroShuttle(
                                        FileImage(File(ThumbCache.instance
                                                .thumbPathSync(e.path) ??
                                            e.path))),
                                    placeholderBuilder: (c, size, child) =>
                                        galleryHeroPlaceholder(
                                            _fullscreen ? 0 : AppRadius.float),
                                    child: imageBox),
                          ),
                        );
                      });
                    },
                  ),
                ),
              ),
              if (_fullscreen) ...[
                Positioned(
                  left: 16,
                  top: 10,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.badge,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text('${_index + 1} / ${widget.images.length}',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: kInk)),
                  ),
                ),
                Positioned(
                  right: 16,
                  top: 10,
                  child: _roundBtn(Icons.fullscreen_exit, '退出全屏', () {
                    setState(() => _fullscreen = false);
                  }),
                ),
              ],
              if (_zoomed)
                Positioned(
                  right: _fullscreen ? 76 : 16,
                  top: 10,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _resetZoom,
                    child: Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 13),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.badge,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        boxShadow: AppShadow.md,
                      ),
                      child: Text('还原',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: kInk)),
                    ),
                  ),
                ),
              if (!_fullscreen && im.kind == '超分' && im.sourcePath.isNotEmpty)
                Positioned(
                  right: 28,
                  bottom: 18,
                  child: GestureDetector(
                    onTap: () => _openCompare(im),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 13, vertical: 8),
                      decoration: BoxDecoration(
                        color: AppColors.capsule,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        boxShadow: AppShadow.md,
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.compare, size: 16, color: kBlue),
                        const SizedBox(width: 6),
                        Text('对比原图',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: kInk)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
          if (!_fullscreen) _bottomSheet(im),
        ]),
      ),
    );
  }
}
