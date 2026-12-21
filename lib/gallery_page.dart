part of 'main.dart';

// 由 main.dart 机械拆分（P1 降回归风险），与主页共享私有符号。

class GalleryPage extends StatefulWidget {
  final List<GenImage> images;
  final VoidCallback onChanged;
  final void Function(GenImage img) onReuse;
  final void Function(GenImage img) onRegenerate;
  final void Function(GenImage img) onImg2Img;
  final void Function(GenImage img) onUpscale;
  final void Function(GenImage img) onInpaint;
  final Future<bool> Function() onImport;
  final VoidCallback? onClose; // 保活模式关闭=隐藏不销毁
  final bool artistTestMode; // 画师测试开启时显示「画师」分页
  final int testedArtistCount; // 已测试画师数量
  final int revision; // 图片增删版本号，变化时刷新列表
  const GalleryPage({
    super.key,
    required this.images,
    required this.onChanged,
    required this.onReuse,
    required this.onRegenerate,
    required this.onImg2Img,
    required this.onUpscale,
    required this.onInpaint,
    required this.onImport,
    this.onClose,
    this.artistTestMode = false,
    this.testedArtistCount = 0,
    this.revision = 0,
  });
  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  int _tab = 0; // 0 全部 1 收藏 2 超分 3 画师（画师测试开启时）
  String _query = '';
  String _modelFilter = '全部模型'; // 存模型 id 或「全部模型」
  String _ratioFilter = '全部比例';
  bool _newestFirst = true;
  bool _selecting = false;
  final Set<String> _selected = {};
  final ScrollController _scroll = ScrollController();
  final FocusNode _searchFocus = FocusNode();
  // 头部折叠走 ValueNotifier 局部刷新，滚动时不重建瀑布流
  final ValueNotifier<bool> _headerCollapsedN = ValueNotifier(false);
  bool get _headerCollapsed => _headerCollapsedN.value;
  set _headerCollapsed(bool v) => _headerCollapsedN.value = v;
  double _lastOffset = 0;
  // 分页渲染：进页只构建首屏附近卡片，滚近底部再扩，避免全量解码长帧
  int _renderCount = 36;
  List<GenImage>? _filteredCache;
  String _filteredKey = '';
  int _lastImageCount = -1;

  bool get _filterActive =>
      _query.isNotEmpty ||
      _modelFilter != '全部模型' ||
      _ratioFilter != '全部比例' ||
      !_newestFirst;

  int get _favCount => widget.images.where((e) => e.favorite).length;
  int get _srCount => widget.images.where((e) => e.kind == '超分').length;
  // 画师分页：画师测试期间收藏的画师作品（提示词含 artist: 且已收藏）
  bool _isArtistWork(GenImage e) =>
      e.favorite && e.prompt.toLowerCase().contains('artist:');
  int get _artistCount => widget.images.where(_isArtistWork).length;

  @override
  void initState() {
    super.initState();
    _lastImageCount = widget.images.length;
    _scroll.addListener(_onScroll);
    _searchFocus.addListener(() {
      if (_searchFocus.hasFocus && _headerCollapsed) {
        _headerCollapsed = false;
      }
    });
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final offset = _scroll.offset;
    // 滚近底部扩一页渲染（提前 1200px 预扩，滚动不露白）
    final pos = _scroll.position;
    if (pos.maxScrollExtent - offset < 1200 &&
        _renderCount < _filtered.length) {
      setState(() => _renderCount += 36);
    }
    final delta = offset - _lastOffset;
    _lastOffset = offset;
    if (_selecting || _searchFocus.hasFocus) return;
    if (offset < 24 && _headerCollapsed) {
      _headerCollapsed = false;
    } else if (offset > 80 && delta > 6 && !_headerCollapsed) {
      _headerCollapsed = true;
    } else if (delta < -6 && _headerCollapsed) {
      _headerCollapsed = false;
    }
  }

  @override
  void didUpdateWidget(GalleryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) {
      _filteredCache = null;
      _filteredKey = '';
      // 有新图进来：回到顶部让最新图可见，渲染页数重置
      if (_lastImageCount >= 0 && widget.images.length > _lastImageCount) {
        _renderCount = 36;
        if (_scroll.hasClients) _scroll.jumpTo(0);
        _headerCollapsed = false;
      }
    }
    _lastImageCount = widget.images.length;
  }

  @override
  void dispose() {
    _scroll.dispose();
    _searchFocus.dispose();
    _headerCollapsedN.dispose();
    super.dispose();
  }

  List<GenImage> get _filtered {
    // 过滤+排序结果缓存：滚动/头部折叠等重建不再全量重算
    final key =
        '$_tab|$_query|$_modelFilter|$_ratioFilter|$_newestFirst|${widget.images.length}|$_favCount|$_srCount|${widget.images.isEmpty ? '' : widget.images.last.path}';
    final cached = _filteredCache;
    if (cached != null && _filteredKey == key) return cached;
    var list = widget.images.reversed.toList();
    if (_tab == 1) list = list.where((e) => e.favorite).toList();
    if (_tab == 2) list = list.where((e) => e.kind == '超分').toList();
    if (_tab == 3) list = list.where(_isArtistWork).toList();
    if (_query.isNotEmpty) {
      list = list
          .where((e) =>
              e.prompt.toLowerCase().contains(_query.toLowerCase()) ||
              '${e.seed}'.contains(_query))
          .toList();
    }
    if (_modelFilter != '全部模型') {
      list = list.where((e) => e.model == _modelFilter).toList();
    }
    if (_ratioFilter != '全部比例') {
      list = list.where((e) => e.ratioLabel == _ratioFilter).toList();
    }
    list.sort((a, b) => _newestFirst
        ? b.createdAt.compareTo(a.createdAt)
        : a.createdAt.compareTo(b.createdAt));
    _filteredCache = list;
    _filteredKey = key;
    return list;
  }

  Widget _galleryMasonry(List<GenImage> list) {
    final shown =
        list.length > _renderCount ? list.sublist(0, _renderCount) : list;
    final cols = <List<GenImage>>[[], []];
    final heights = [0.0, 0.0];
    for (final img in shown) {
      final aspect = img.height == 0 ? 0.75 : img.width / img.height;
      final i = heights[0] <= heights[1] ? 0 : 1;
      cols[i].add(img);
      heights[i] += 1 / aspect.clamp(0.45, 1.8);
    }
    return SingleChildScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 22),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: _galleryColumn(cols[0])),
        const SizedBox(width: 10),
        Expanded(child: _galleryColumn(cols[1])),
      ]),
    );
  }

  Widget _galleryColumn(List<GenImage> images) {
    return Column(children: [
      for (final img in images)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: RepaintBoundary(child: _galleryCard(img)),
        ),
    ]);
  }

  Widget _galleryCard(GenImage img) {
    final selected = _selected.contains(img.path);
    final aspect =
        (img.height == 0 ? 0.75 : img.width / img.height).clamp(0.45, 1.8);
    return GestureDetector(
      onTap: () {
        if (_selecting) {
          setState(() =>
              selected ? _selected.remove(img.path) : _selected.add(img.path));
        } else {
          _openDetail(img);
        }
      },
      onLongPress: () => setState(() {
        _selecting = true;
        _selected.add(img.path);
      }),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: (_selecting && selected)
              ? Border.all(color: kBlue, width: 2.5)
              : null,
          boxShadow: const [
            BoxShadow(
                color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1)),
            BoxShadow(
                color: Color(0x14000000), blurRadius: 22, offset: Offset(0, 8)),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: AspectRatio(
            aspectRatio: aspect,
            child: Stack(children: [
              Positioned.fill(
                child: Image.file(
                    File(ThumbCache.instance.thumbPathSync(img.path) ??
                        img.path),
                    fit: BoxFit.cover,
                    cacheWidth: 420,
                    gaplessPlayback: true),
              ),
              // 左下比例尺寸胶囊（原型）+ 功能角标叠在其上
              Positioned(
                left: 8,
                bottom: 8,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (img.kind != '文生图' || img.refCount > 0) ...[
                      _cardBadge(
                          [
                            if (img.kind == '超分')
                              '超分 ${img.scaleLabel}${img.stripped ? ' · 已擦除' : ''}'
                            else if (img.kind != '文生图')
                              img.kind,
                            if (img.refCount > 0) '参考 ×${img.refCount}',
                          ].join(' · '),
                          blue: true),
                      const SizedBox(height: 5),
                    ],
                    _cardBadge(
                        '${img.ratioLabel} · ${img.width}×${img.height}'),
                  ],
                ),
              ),
              if (_selecting)
                Positioned(
                  top: 8,
                  left: 8,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: selected ? kBlue : Colors.white.withOpacity(0.85),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.check,
                        size: 16, color: selected ? Colors.white : kGray),
                  ),
                ),
              Positioned(
                top: 8,
                right: 8,
                child: GestureDetector(
                  onTap: () {
                    setState(() => img.favorite = !img.favorite);
                    widget.onChanged();
                  },
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.85),
                      shape: BoxShape.circle,
                      boxShadow: AppShadow.sm,
                    ),
                    child: Icon(
                      img.favorite ? Icons.favorite : Icons.favorite_border,
                      size: 19,
                      color: img.favorite ? kBlue : kGray,
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _cardBadge(String text, {bool blue = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.85),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: blue ? kBlue : kGray),
      ),
    );
  }

  /// 原型三枚下拉胶囊：白底、圆角 99、右侧 chevron；选中非默认时蓝 tint+蓝描边。
  Widget _filterPill(String label, bool active, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 38,
          decoration: BoxDecoration(
            color: active ? kBlue.withOpacity(0.10) : Colors.white,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
                color: active ? kBlue.withOpacity(0.35) : AppColors.line),
            boxShadow: AppShadow.sm,
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Flexible(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? kBlue : kInk)),
            ),
            const SizedBox(width: 2),
            Icon(Icons.expand_more, size: 17, color: active ? kBlue : kGray),
          ]),
        ),
      ),
    );
  }

  Future<void> _pickFilter({
    required String title,
    required List<(String, String)> options, // (value, label)
    required String current,
    required void Function(String) onPick,
  }) async {
    final picked = await showFrostedPanel<String>(
      context,
      maxHeightFactor: 0.6,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 8),
            for (final (value, label) in options)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(label,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: value == current
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: value == current ? kBlue : kInk)),
                trailing: value == current
                    ? Icon(Icons.check, color: kBlue, size: 20)
                    : null,
                onTap: () => Navigator.pop(context, value),
              ),
          ]),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => onPick(picked));
  }

  String get _modelLabel => _modelFilter == '全部模型'
      ? '全部模型'
      : kModels
          .firstWhere((m) => m.id == _modelFilter,
              orElse: () => ModelOption(_modelFilter, _modelFilter))
          .label;

  Widget _emptyState() {
    final totallyEmpty = widget.images.isEmpty;
    final (icon, text) = totallyEmpty
        ? (Icons.photo_library_outlined, '还没有图片，去生成第一张吧')
        : _tab == 3
            ? (Icons.palette_outlined,
                '还没有收藏的画师作品\n画师测试生成的图点爱心收藏后会单独放这里\n已测试画师 ${widget.testedArtistCount} 位')
            : _tab == 2
            ? (Icons.zoom_in, '还没有超分图片\n在详情或功能列表里对图片超分')
            : _tab == 1
                ? (Icons.favorite_border, '还没有收藏\n长按主页图片或点卡片爱心收藏')
                : (Icons.search_off, '没有符合筛选的图片');
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (totallyEmpty)
            Image.asset('assets/mascot/full.webp',
                height: 280, fit: BoxFit.contain, cacheHeight: 840)
          else
            Image.asset('assets/mascot/chibi_idle.webp',
                height: 150, fit: BoxFit.contain, cacheHeight: 450),
          const SizedBox(height: 8),
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
                color: AppColors.fill, shape: BoxShape.circle),
            child: Icon(icon, size: 32, color: kGray),
          ),
          const SizedBox(height: 16),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(color: kGray, height: 1.6, fontSize: 14)),
          const SizedBox(height: 20),
          if (totallyEmpty) ...[
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: kBlue,
                  minimumSize: const Size(168, 48),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(99))),
              onPressed: () => Navigator.pop(context),
              child: const Text('去生成'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size(168, 48),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(99)),
                  side: BorderSide(color: kBlue.withOpacity(0.4))),
              onPressed: () async {
                final ok = await widget.onImport();
                if (ok && mounted) setState(() => _tab = 0);
              },
              icon: Icon(Icons.add_photo_alternate_outlined,
                  size: 18, color: kBlue),
              label: Text('导入图片', style: TextStyle(color: kBlue)),
            ),
          ] else if (_filterActive)
            TextButton(
              onPressed: () => setState(() {
                _query = '';
                _modelFilter = '全部模型';
                _ratioFilter = '全部比例';
                _newestFirst = true;
              }),
              child: Text('清除筛选', style: TextStyle(color: kBlue)),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final totallyEmpty = widget.images.isEmpty;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          // 原型头部：大标题 + 计数副标题，右侧选择 + 关闭圆钮
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_selecting ? '已选 ${_selected.length} 张' : '画廊',
                          style: const TextStyle(
                              fontSize: 28,
                              height: 1.15,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.56)),
                      const SizedBox(height: 5),
                      Text(
                          '共 ${widget.images.length} 张 · 已收藏 $_favCount 张 · 超分 $_srCount 张${widget.artistTestMode ? ' · 已测画师 ${widget.testedArtistCount} 位' : ''}',
                          style: TextStyle(fontSize: 13, color: kGray)),
                    ]),
              ),
              TextButton(
                onPressed: totallyEmpty
                    ? null
                    : () => setState(() {
                          _selecting = !_selecting;
                          if (!_selecting) _selected.clear();
                        }),
                child: Text(_selecting ? '取消' : '选择',
                    style: TextStyle(
                        color: totallyEmpty ? kGray.withOpacity(0.5) : kBlue,
                        fontSize: 15,
                        fontWeight: FontWeight.w600)),
              ),
              GestureDetector(
                onTap: () {
                  if (widget.onClose != null) {
                    widget.onClose!();
                  } else {
                    Navigator.pop(context);
                  }
                },
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                      color: AppColors.fill, shape: BoxShape.circle),
                  child: Icon(Icons.close, size: 19, color: kGray),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(
                child: DragSegmented<int>(
                  items: [
                    (0, '全部 ${widget.images.length}'),
                    (1, '收藏 $_favCount'),
                    (2, '超分 $_srCount'),
                    if (widget.artistTestMode) (3, '画师 $_artistCount'),
                  ],
                  selected: _tab,
                  onChanged: (v) => setState(() {
                    _tab = v;
                    _renderCount = 36;
                  }),
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _headerCollapsedN,
                builder: (c, collapsed, _) =>
                    (collapsed && !totallyEmpty)
                        ? Stack(children: [
                  IconButton(
                    tooltip: '展开搜索与筛选',
                    onPressed: () => _headerCollapsed = false,
                    icon:
                        Icon(Icons.tune, color: _filterActive ? kBlue : kGray),
                  ),
                  if (_filterActive)
                    Positioned(
                      right: 10,
                      top: 10,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                            color: kBlue, shape: BoxShape.circle),
                      ),
                    ),
                          ])
                        : const SizedBox.shrink(),
              ),
            ]),
          ),
          // 空画廊时搜索/筛选收起不占位（截图对照）
          ValueListenableBuilder<bool>(
            valueListenable: _headerCollapsedN,
            builder: (c, collapsed, _) => AnimatedSize(
            duration: const Duration(milliseconds: 290),
            curve: AppMotion.ease,
            alignment: Alignment.topCenter,
            child: (totallyEmpty || (collapsed && !_selecting))
                ? const SizedBox(width: double.infinity, height: 6)
                : Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                      child: TextField(
                        focusNode: _searchFocus,
                        decoration: InputDecoration(
                          hintText: '搜索提示词或种子',
                          prefixIcon: Icon(Icons.search, color: kGray),
                          filled: true,
                          fillColor: AppColors.fill,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 12),
                          constraints:
                              const BoxConstraints.tightFor(height: 40),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                          isDense: true,
                        ),
                        onChanged: (v) => setState(() {
                          _query = v.trim();
                          _renderCount = 36;
                        }),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(children: [
                        _filterPill(_modelLabel, _modelFilter != '全部模型', () {
                          _pickFilter(
                            title: '模型',
                            options: [
                              ('全部模型', '全部模型'),
                              for (final m in kModels) (m.id, m.label),
                            ],
                            current: _modelFilter,
                            onPick: (v) => _modelFilter = v,
                          );
                        }),
                        const SizedBox(width: 8),
                        _filterPill(_ratioFilter, _ratioFilter != '全部比例', () {
                          _pickFilter(
                            title: '比例',
                            options: const [
                              ('全部比例', '全部比例'),
                              ('竖', '竖图'),
                              ('方', '方图'),
                              ('横', '横图'),
                              ('长', '长图'),
                            ],
                            current: _ratioFilter,
                            onPick: (v) => _ratioFilter = v,
                          );
                        }),
                        const SizedBox(width: 8),
                        _filterPill(
                            _newestFirst ? '最新优先' : '最旧优先', !_newestFirst, () {
                          _pickFilter(
                            title: '排序',
                            options: const [
                              ('new', '最新优先'),
                              ('old', '最旧优先'),
                            ],
                            current: _newestFirst ? 'new' : 'old',
                            onPick: (v) => _newestFirst = v == 'new',
                          );
                        }),
                      ]),
                    ),
                  ]),
            ),
          ),
          Expanded(
            child: list.isEmpty ? _emptyState() : _galleryMasonry(list),
          ),
        ]),
      ),
      bottomNavigationBar: _selecting
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: Row(children: [
                  TextButton(
                    onPressed: () => setState(() {
                      if (_selected.length == list.length) {
                        _selected.clear();
                      } else {
                        _selected
                          ..clear()
                          ..addAll(list.map((e) => e.path));
                      }
                    }),
                    child: Text(
                        _selected.length == list.length && list.isNotEmpty
                            ? '全不选'
                            : '全选'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () {
                            for (final e in widget.images) {
                              if (_selected.contains(e.path)) e.favorite = true;
                            }
                            widget.onChanged();
                            setState(() {});
                          },
                    child: const Text('收藏'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final paths = _selected
                                .where((path) => File(path).existsSync())
                                .toList();
                            final ok = await SaveExport.saveAllToGallery(paths,
                                format: SettingsStore
                                    .instance.settings.exportFormat,
                                quality: SettingsStore
                                    .instance.settings.exportQuality);
                            if (mounted) {
                              showTopToast(context, '已保存 $ok 张到相册');
                            }
                          },
                    child: const Text('保存'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final paths = _selected
                                .where((path) => File(path).existsSync())
                                .toList();
                            try {
                              final done = await SaveExport.exportZip(
                                  paths, 'novelai_${paths.length}张.zip',
                                  format: SettingsStore
                                      .instance.settings.exportFormat,
                                  quality: SettingsStore
                                      .instance.settings.exportQuality);
                              if (mounted && done) {
                                showTopToast(context, '已导出 zip');
                              }
                            } catch (e) {
                              if (mounted) {
                                showTopToast(context, '导出失败：$e');
                              }
                            }
                          },
                    child: const Text('导出'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final files = _selected
                                .where((path) => File(path).existsSync())
                                .map((path) => XFile(path))
                                .toList();
                            if (files.isNotEmpty) {
                              await SharePlus.instance.share(ShareParams(
                                  files: files, text: '水苍玉图片'));
                            }
                          },
                    child: const Text('分享'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: Text('删除选中的 ${_selected.length} 张？'),
                                actions: [
                                  TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: const Text('取消')),
                                  FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      child: const Text('删除')),
                                ],
                              ),
                            );
                            if (ok == true) {
                              widget.images.removeWhere((e) {
                                if (!_selected.contains(e.path)) return false;
                                try {
                                  File(e.path).deleteSync();
                                } catch (_) {}
                                return true;
                              });
                              _selected.clear();
                              _selecting = false;
                              widget.onChanged();
                              if (mounted) setState(() {});
                            }
                          },
                    child: Text('删除',
                        style: TextStyle(color: AppColors.red)),
                  ),
                ]),
              ),
            )
          : null,
    );
  }

  void _openDetail(GenImage img) {
    final list = _filtered;
    final index = list.indexOf(img);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ImageDetailPage(
          images: list,
          initialIndex: index < 0 ? 0 : index,
          onChanged: () {
            widget.onChanged();
            if (mounted) setState(() {});
          },
          onReuse: (im) {
            Navigator.pop(context); // 关详情（画廊保活层由回调隐藏）
            widget.onReuse(im);
          },
          onRegenerate: (im) {
            Navigator.pop(context);
            widget.onRegenerate(im);
          },
          onImg2Img: (im) {
            Navigator.pop(context);
            widget.onImg2Img(im);
          },
          onUpscale: (im) => widget.onUpscale(im),
          onInpaint: (im) => widget.onInpaint(im),
          onDelete: (im) {
            widget.images.remove(im);
            try {
              File(im.path).deleteSync();
            } catch (_) {}
            widget.onChanged();
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }
}
