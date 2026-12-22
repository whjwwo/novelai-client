part of 'main.dart';

// 由 main.dart 机械拆分（P1 降回归风险），与主页共享私有符号。

class ImageDetailPage extends StatefulWidget {
  final List<GenImage> images;
  final int initialIndex;
  final VoidCallback onChanged;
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
  bool _expanded = false;

  GenImage get img => widget.images[_index.clamp(0, widget.images.length - 1)];

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  String _dateText(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.month}月${d.day}日 ${two(d.hour)}:${two(d.minute)}';
  }

  Widget _action(IconData icon, String label, VoidCallback? onTap,
      {bool active = false}) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon,
              size: 23,
              color: onTap == null
                  ? kGray.withOpacity(0.4)
                  : active
                      ? kBlue
                      : kInk),
          const SizedBox(height: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: onTap == null
                      ? kGray.withOpacity(0.4)
                      : active
                          ? kBlue
                          : kInk)),
        ]),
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
              if (mounted) showErrorToast(context, '保存失败：$e', next: '检查存储空间后重试');
            }
          },
          onExport: () async {
            try {
              final done = await SaveExport.exportFile(im.path,
                  format: SettingsStore.instance.settings.exportFormat,
                  quality: SettingsStore.instance.settings.exportQuality);
              if (mounted && done) showTopToast(context, '已导出');
            } catch (e) {
              if (mounted) showErrorToast(context, '导出失败：$e', next: '检查存储空间后重试');
            }
          },
        ),
      ),
    );
  }

  Future<void> _moreMenu() async {
    final im = img;
    await showFrostedPanel<void>(
      context,
      maxHeightFactor: 0.55,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.copy_outlined, color: kBlue),
              title: const Text('复制提示词'),
              onTap: () {
                Navigator.pop(context);
                Clipboard.setData(ClipboardData(text: im.prompt));
                showTopToast(this.context, '提示词已复制');
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.casino_outlined, color: kBlue),
              title: const Text('复制种子'),
              onTap: () {
                Navigator.pop(context);
                Clipboard.setData(ClipboardData(text: '${im.seed}'));
                showTopToast(this.context, '种子已复制');
              },
            ),
            if (im.kind == '超分' && im.sourcePath.isNotEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.compare, color: kBlue),
                title: const Text('对比原图'),
                subtitle: Text('原图 / 超分 ${im.scaleLabel} 拖线对比'),
                onTap: () {
                  Navigator.pop(context);
                  _openCompare(im);
                },
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.ios_share_outlined, color: kBlue),
              title: const Text('分享'),
              onTap: () async {
                Navigator.pop(context);
                await SharePlus.instance.share(ShareParams(
                    files: [XFile(im.path)], text: '水苍玉图片'));
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.folder_open_outlined, color: kBlue),
              title: const Text('导出到…'),
              subtitle: const Text('在文件管理器选择保存位置'),
              onTap: () async {
                Navigator.pop(context);
                try {
                  final done = await SaveExport.exportFile(im.path,
                      format: SettingsStore.instance.settings.exportFormat,
                      quality: SettingsStore.instance.settings.exportQuality);
                  if (mounted && done) showTopToast(this.context, '已导出');
                } catch (e) {
                  if (mounted) showErrorToast(this.context, '导出失败：$e', next: '检查存储空间后重试');
                }
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.brush_outlined, color: kBlue),
              title: const Text('局部重绘'),
              onTap: () {
                Navigator.pop(context);
                widget.onInpaint(im);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline, color: AppColors.red),
              title: Text('删除图片', style: TextStyle(color: AppColors.red)),
              onTap: () async {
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
                    setState(() {
                      widget.images.remove(im);
                      _index = _index.clamp(0, widget.images.length - 1);
                    });
                  }
                }
              },
            ),
          ]),
        ),
      ),
    );
  }

  /// 可长按选择的提示词块：长按拖选复制片段，右上角一键复制整段。
  Widget _copyablePrompt(String label, String text,
      {bool collapsed = false, Color? labelColor}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(label,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w600, color: labelColor ?? kGray)),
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
              color: kBlue.withOpacity(0.08),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.copy_outlined, size: 13, color: kBlue),
              SizedBox(width: 4),
              Text('复制整段',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: kBlue)),
            ]),
          ),
        ),
      ]),
      const SizedBox(height: 4),
      TextSelectionTheme(
        data: TextSelectionThemeData(
          selectionColor: kBlue.withOpacity(0.25),
          cursorColor: kBlue,
          selectionHandleColor: kBlue,
        ),
        child: SelectableText(
          text,
          maxLines: collapsed ? 2 : null,
          style: TextStyle(
              fontFamily: 'monospace', fontSize: 13, height: 1.55, color: kGray),
        ),
      ),
    ]);
  }

  /// 超分擦除图：回读文件实际元数据展示擦除效果，
  /// 与本地记录的原图提示词区分标注。
  Widget _strippedMetaSection(GenImage im) {
    return FutureBuilder(
      future: MetadataGuard.readDisplay(im.path),
      builder: (context, snap) {
        final data = snap.data;
        final Widget body;
        if (snap.connectionState != ConnectionState.done) {
          body = Text('正在回读擦除后元数据…',
              style: TextStyle(fontSize: 13, color: kGray));
        } else if (data == null) {
          body = Text('已擦除 · 无法回读元数据（非 PNG）',
              style: TextStyle(fontSize: 13, color: kGray));
        } else if (!data.hasMeta) {
          body = Text('已擦除 · 无提示词元数据（正面/负面均已擦净）',
              style: TextStyle(fontSize: 13, color: kGray));
        } else {
          body = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('擦除后显示（自定义元数据）· 长按可选择复制',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: kBlue)),
                const SizedBox(height: 6),
                if (data.positive.isEmpty)
                  Text('正面：（空）',
                      style: TextStyle(fontSize: 13, color: kGray))
                else
                  _copyablePrompt('正面', data.positive,
                      collapsed: !_expanded, labelColor: kBlue),
                if (_expanded) ...[
                  const SizedBox(height: 8),
                  if (data.negative.isEmpty)
                    Text('负面：（空）',
                        style: TextStyle(fontSize: 13, color: kGray))
                  else
                    _copyablePrompt('负面', data.negative, labelColor: kBlue),
                ],
              ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          body,
          const SizedBox(height: 4),
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? '收起' : '展开全文',
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600, color: kBlue)),
          ),
          if (_expanded && im.prompt.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('原图提示词（仅本地记录，文件内已擦除）',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: kGray)),
            const SizedBox(height: 6),
            _copyablePrompt('正面', im.prompt),
            if (im.uc.isNotEmpty) ...[
              const SizedBox(height: 8),
              _copyablePrompt('负面', im.uc),
            ],
            if (im.charPrompt.isNotEmpty) ...[
              const SizedBox(height: 8),
              _copyablePrompt('角色', im.charPrompt),
            ],
          ],
        ]);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final im = img;
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          // 原型顶部：返回圆钮 + 居中计数
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(children: [
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: AppColors.badge,
                    shape: BoxShape.circle,
                    boxShadow: AppShadow.sm,
                  ),
                  child: Icon(Icons.chevron_left, size: 26, color: kInk),
                ),
              ),
              Expanded(
                child: Text('${_index + 1} / ${widget.images.length}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: kGray)),
              ),
              const SizedBox(width: 44),
            ]),
          ),
          Expanded(
            child: Stack(children: [
              PageView.builder(
                controller: _page,
                itemCount: widget.images.length,
                onPageChanged: (i) => setState(() {
                  _index = i;
                  _expanded = false;
                }),
                itemBuilder: (context, i) {
                  final e = widget.images[i];
                  // 按真实宽高比完整显示：横图横排、竖图竖排，不裁切
                  final aspect =
                      e.height > 0 ? e.width / e.height : 832 / 1216;
                  return LayoutBuilder(builder: (c, cons) {
                    final availW = cons.maxWidth - 40;
                    final availH = cons.maxHeight - 24;
                    var w = availW;
                    var h = w / aspect;
                    if (h > availH) {
                      h = availH;
                      w = h * aspect;
                    }
                    return Center(
                      child: Container(
                        width: w,
                        height: h,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(AppRadius.float),
                          boxShadow: AppShadow.md,
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.float),
                          child: Image.file(File(e.path),
                              fit: BoxFit.cover,
                              cacheWidth: 960,
                              gaplessPlayback: true),
                        ),
                      ),
                    );
                  });
                },
              ),
              if (im.kind == '超分' && im.sourcePath.isNotEmpty)
                Positioned(
                  right: 40,
                  bottom: 26,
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
                      child:
                          Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.compare, size: 16, color: kBlue),
                        SizedBox(width: 6),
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
          // 原型底部信息卡
          Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
            decoration: BoxDecoration(
              color: AppColors.capsule,
              borderRadius: BorderRadius.circular(AppRadius.panel),
              boxShadow: AppShadow.md,
            ),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(im.displayTitle,
                          style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.4)),
                    ),
                    Text(_dateText(im.createdAt),
                        style: TextStyle(fontSize: 13, color: kGray)),
                  ]),
                  const SizedBox(height: 8),
                  if (im.kind == '超分' && im.stripped)
                    _strippedMetaSection(im)
                  else if (im.prompt.isNotEmpty) ...[
                    _copyablePrompt('正面提示词 · 长按可选择复制', im.prompt,
                        collapsed: !_expanded),
                    const SizedBox(height: 4),
                    GestureDetector(
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Text(_expanded ? '收起' : '展开全文',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: kBlue)),
                    ),
                    if (_expanded && im.uc.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _copyablePrompt('负面', im.uc),
                    ],
                    if (_expanded && im.charPrompt.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _copyablePrompt('角色', im.charPrompt),
                    ],
                  ] else
                    Text('无提示词元数据（外部图片）',
                        style: TextStyle(fontSize: 13, color: kGray)),
                  const SizedBox(height: 8),
                  Text(
                    '${im.modelLabel} · ${im.width}×${im.height} · ${im.steps} 步 · CFG ${im.cfg.toStringAsFixed(1)} · seed ${im.seed}'
                    '${im.kind == '超分' ? ' · 超分 ${im.scaleLabel}${im.stripped ? ' · 已擦除' : ''}' : ''}'
                    '${im.refCount > 0 ? ' · 参考 ×${im.refCount}' : ''}',
                    style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12.5,
                        height: 1.5,
                        color: kGray),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Divider(height: 1, color: AppColors.line),
                  ),
                  Row(children: [
                    _action(
                        im.favorite ? Icons.favorite : Icons.favorite_border,
                        im.favorite ? '已收藏' : '收藏', () {
                      setState(() => im.favorite = !im.favorite);
                      widget.onChanged();
                    }, active: im.favorite),
                    _action(Icons.edit_outlined, '复用',
                        im.kind == '超分' ? null : () => widget.onReuse(im)),
                    _action(Icons.refresh, '再生成',
                        im.kind == '超分' ? null : () => widget.onRegenerate(im)),
                    _action(
                        Icons.open_in_full, '超分', () => widget.onUpscale(im)),
                    _action(Icons.photo_library_outlined, '图生图',
                        () => widget.onImg2Img(im)),
                    _action(Icons.download_outlined, '保存', () async {
                      try {
                        await SaveExport.saveToGallery(im.path,
                            format:
                                SettingsStore.instance.settings.exportFormat,
                            quality:
                                SettingsStore.instance.settings.exportQuality);
                        if (mounted) showTopToast(context, '已保存到相册');
                      } catch (e) {
                        if (mounted) showErrorToast(context, '保存失败：$e', next: '检查存储空间后重试');
                      }
                    }),
                    _action(Icons.more_horiz, '更多', _moreMenu),
                  ]),
                ]),
          ),
        ]),
      ),
    );
  }
}
