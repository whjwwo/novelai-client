part of 'main.dart';

// 由 main.dart 机械拆分（P1 降回归风险），与主页共享私有符号。
// 2026-12-22 画廊审计 P0+P1：头部去重计数、徽章收敛、筛选面板不透明+
// 计数+48 行高、日期分组、2/3/4 列（持久化）、快速滚动日期气泡、
// 搜索历史/高频词/结果数/一键清除、重复识别、多选滑动选择、
// 排序新增收藏优先/尺寸大到小、Hero 转场、缩略图占位底色。

class GalleryPage extends StatefulWidget {
  final List<GenImage> images;
  final VoidCallback onChanged;
  // 收藏小变更专用回调：主页防抖合并 _saveIndex（审计 P1-4），
  // 不与删除/复用等需立即落盘的 onChanged 混走；为空回退 onChanged。
  final VoidCallback? onFavoriteChanged;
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
    this.onFavoriteChanged,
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
  String _sort = 'new'; // new 最新 / old 最旧 / fav 收藏优先 / size 尺寸大到小
  bool _dupOnly = false; // 重复检测：只看重复图（筛选面板入口）
  bool _selecting = false;
  final Set<String> _selected = {};
  final ScrollController _scroll = ScrollController();
  final FocusNode _searchFocus = FocusNode();
  final TextEditingController _searchCtl = TextEditingController();
  // 搜索防抖（审计 P1-2）：每键全量扫描+排序+布局在 4931 张下掉帧，
  // 停手 150ms 才真正过滤；拼音组合输入也不再逐键触发。
  Timer? _searchDebounce;
  // 头部折叠走 ValueNotifier 局部刷新，滚动时不重建瀑布流
  final ValueNotifier<bool> _headerCollapsedN = ValueNotifier(false);
  bool get _headerCollapsed => _headerCollapsedN.value;
  set _headerCollapsed(bool v) => _headerCollapsedN.value = v;
  double _lastOffset = 0;
  // 窗口化渲染（v0.10.1-beta.3）：旧实现 SingleChildScrollView+Column
  // 把已渲染卡片全留在树里只增不减，4931 张滑深了几千个卡片/图层
  // 常驻、每次扩页整表重建布局，越滑越卡直至加载不出。现在按
  // aspect 预计算瀑布流坐标，只构建视口上下各 1400px 内的卡片，
  // 其余用等高占位撑总高，滚动位置与总高不变、卡片数恒定约几十。
  double _winOffset = 0;
  // 当前窗口内可见原图路径（缩略图就绪时判断要不要刷新、修剪卡片 key）
  final Set<String> _visiblePaths = {};
  // 布局缓存：过滤列表实例+列数+宽度不变就不重算坐标/日期分组
  List<GenImage>? _layoutList;
  int _layoutCols = 0;
  double _layoutWidth = 0;
  List<_GallerySection> _layoutSections = const [];
  List<GenImage>? _filteredCache;
  String _filteredKey = '';
  int _lastImageCount = -1;
  // 列数 2/3/4，持久化（新 key galleryColumns，旧设置默认 2）
  late int _columns = SettingsStore.instance.settings.galleryColumns;
  // 滑动多选：卡片 GlobalKey 做长按拖动命中测试
  final Map<String, GlobalKey> _cardKeys = {};
  // 快速滚动条：滚动比例走 notifier，拖动时显示日期气泡
  final ValueNotifier<double> _scrollFractionN = ValueNotifier(0);
  bool _scrubbing = false;
  String _scrubLabel = '';
  // 重复/高频词缓存（按 revision+张数失效）
  String _metaCacheKey = '';
  Set<String> _duplicatePaths = {};
  List<String> _hotTags = [];

  bool get _filterActive =>
      _query.isNotEmpty ||
      _modelFilter != '全部模型' ||
      _ratioFilter != '全部比例' ||
      _sort != 'new' ||
      _dupOnly;

  // 计数缓存（审计 P1-3）：旧实现每次 build 全量扫 4931 张算收藏/超分/
  // 画师数，且 _filtered 的 key 里又算一遍。现在按
  // revision+张数+收藏版本号+末图 一次单趟算齐三项，build 只读缓存；
  // 收藏切换 bump _favVersion 失效，外部增删靠 revision 失效。
  int _favVersion = 0;
  String _countsKey = '';
  (int, int, int) _counts = (0, 0, 0);
  (int, int, int) get _cachedCounts {
    final key =
        '${widget.revision}|${widget.images.length}|$_favVersion|${widget.images.isEmpty ? '' : widget.images.last.path}';
    if (_countsKey != key) {
      var fav = 0, sr = 0, artist = 0;
      for (final e in widget.images) {
        if (e.favorite) {
          fav++;
          if (_isArtistWork(e)) artist++;
        }
        if (e.kind == '超分') sr++;
      }
      _counts = (fav, sr, artist);
      _countsKey = key;
    }
    return _counts;
  }

  int get _favCount => _cachedCounts.$1;
  int get _srCount => _cachedCounts.$2;
  // 画师分页：画师测试期间收藏的画师作品（提示词含 artist: 且已收藏）。
  // 只查 prompt 本身，不走全 haystack——旧实现没点画师分页也把全库
  // searchHay 建出来常驻内存（审计 P1-3）。
  bool _isArtistWork(GenImage e) =>
      e.favorite && e.prompt.toLowerCase().contains('artist:');
  int get _artistCount => _cachedCounts.$3;

  /// 收藏变更统一入口：失效计数缓存 + 走防抖落盘回调。
  void _notifyFavoriteChanged() {
    _favVersion++;
    _filteredCache = null;
    _filteredKey = '';
    (widget.onFavoriteChanged ?? widget.onChanged)();
  }

  static const _sortLabels = {
    'new': '最新优先',
    'old': '最旧优先',
    'fav': '收藏优先',
    'size': '尺寸大到小',
  };

  @override
  void initState() {
    super.initState();
    _lastImageCount = widget.images.length;
    _scroll.addListener(_onScroll);
    ThumbCache.instance.readyNotifier.addListener(_onThumbReady);
    // 重复/高频词：小图库同步算（徽章首帧就在），大图库 isolate 后台算
    _ensureMeta();
    _searchFocus.addListener(() {
      if (_searchFocus.hasFocus && _headerCollapsed) {
        _headerCollapsed = false;
      }
      // 输入后没按搜索键就离开（点图/收键盘）也记住最近搜索
      if (!_searchFocus.hasFocus) _saveSearchHistory(_query);
      if (mounted) setState(() {}); // 焦点变化显隐搜索历史/高频词
    });
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final offset = _scroll.offset;
    final pos = _scroll.position;
    if (pos.maxScrollExtent > 0) {
      final f = (offset / pos.maxScrollExtent).clamp(0.0, 1.0);
      if ((f - _scrollFractionN.value).abs() > 0.002) {
        _scrollFractionN.value = f;
      }
    }
    // 窗口跟随滚动：偏移跨过 500px 才重建窗口，避免逐帧 setState
    if ((offset - _winOffset).abs() > 500) {
      setState(() => _winOffset = offset);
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
        _winOffset = 0;
        if (_scroll.hasClients) _scroll.jumpTo(0);
        _headerCollapsed = false;
      }
    }
    _lastImageCount = widget.images.length;
  }

  void _onThumbReady() {
    final ready = ThumbCache.instance.lastReadyOriginal;
    if (ready != null && _visiblePaths.contains(ready) && mounted) {
      setState(() {});
    }
  }

  /// 筛选/分页/搜索变化后回到顶部（窗口随 offset 走，不回顶会停在深处）
  void _resetScroll() {
    _winOffset = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    ThumbCache.instance.readyNotifier.removeListener(_onThumbReady);
    _scroll.dispose();
    _searchFocus.dispose();
    _searchCtl.dispose();
    _headerCollapsedN.dispose();
    _scrollFractionN.dispose();
    super.dispose();
  }

  /// 当前分页（全部/收藏/超分/画师）下的基础列表，筛选计数以此为准。
  List<GenImage> get _tabBase {
    var list = widget.images.reversed.toList();
    if (_tab == 1) list = list.where((e) => e.favorite).toList();
    if (_tab == 2) list = list.where((e) => e.kind == '超分').toList();
    if (_tab == 3) list = list.where(_isArtistWork).toList();
    return list;
  }

  List<GenImage> get _filtered {
    // 过滤+排序结果缓存：滚动/头部折叠等重建不再全量重算
    final key =
        '$_tab|$_query|$_modelFilter|$_ratioFilter|$_sort|$_dupOnly|${widget.revision}|${widget.images.length}|$_favCount|$_srCount|${widget.images.isEmpty ? '' : widget.images.last.path}';
    final cached = _filteredCache;
    if (cached != null && _filteredKey == key) return cached;
    var list = _tabBase;
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      // haystack 每图只拼一次并缓存：4931 张逐键全量 toLowerCase 是搜索卡顿源
      list = list.where((e) => e.searchHay.contains(q)).toList();
    }
    if (_modelFilter != '全部模型') {
      list = list.where((e) => e.model == _modelFilter).toList();
    }
    if (_ratioFilter != '全部比例') {
      list = list.where((e) => e.ratioLabel == _ratioFilter).toList();
    }
    if (_dupOnly) {
      _ensureMeta();
      list = list.where((e) => _duplicatePaths.contains(e.path)).toList();
    }
    switch (_sort) {
      case 'old':
        list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      case 'fav':
        list.sort((a, b) {
          if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
          return b.createdAt.compareTo(a.createdAt);
        });
      case 'size':
        list.sort((a, b) {
          final d = (b.width * b.height).compareTo(a.width * a.height);
          return d != 0 ? d : b.createdAt.compareTo(a.createdAt);
        });
      default:
        list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    _filteredCache = list;
    _filteredKey = key;
    return list;
  }

  /// 重复识别与高频标签：4931 张全量拆提示词在主线程要几十上百毫秒，
  /// 改到 isolate 后台算，算完 setState 补徽章/计数；结果按
  /// revision+张数+末图缓存，同一周期只算一次。
  bool _metaRunning = false;
  void _ensureMeta() {
    final key =
        '${widget.revision}|${widget.images.length}|${widget.images.isEmpty ? '' : widget.images.last.path}';
    if (_metaCacheKey == key || _metaRunning) return;
    final rows = <(String, int, int, int, String, int)>[
      for (final e in widget.images)
        (e.path, e.seed, e.width, e.height, e.prompt, e.createdAt)
    ];
    if (rows.length < 300) {
      final r = _computeGalleryMeta(rows);
      _metaCacheKey = key;
      _duplicatePaths = r.$1;
      _hotTags = r.$2;
      return;
    }
    _metaRunning = true;
    compute(_computeGalleryMeta, rows).then((r) {
      _metaRunning = false;
      // 算期间图片又变了：丢弃旧结果，下一帧按新 key 重算
      final nowKey =
          '${widget.revision}|${widget.images.length}|${widget.images.isEmpty ? '' : widget.images.last.path}';
      if (nowKey != key) {
        _ensureMeta();
        return;
      }
      _metaCacheKey = key;
      _duplicatePaths = r.$1;
      _hotTags = r.$2;
      _filteredCache = null;
      _filteredKey = '';
      if (mounted) setState(() {});
    }).catchError((_) {
      _metaRunning = false;
    });
  }

  String _dateLabel(int ms) {
    if (ms <= 0) return '未知日期';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    if (d.year == now.year) return '${d.month}月${d.day}日';
    return '${d.year}年${d.month}月${d.day}日';
  }

  void _clearFilters() {
    _searchDebounce?.cancel();
    setState(() {
      _query = '';
      _searchCtl.clear();
      _modelFilter = '全部模型';
      _ratioFilter = '全部比例';
      _sort = 'new';
      _dupOnly = false;
    });
    _resetScroll();
  }

  void _saveSearchHistory(String q) {
    final v = q.trim();
    if (v.isEmpty) return;
    SettingsStore.instance.update((s) {
      s.gallerySearchHistory
          .removeWhere((e) => e.toLowerCase() == v.toLowerCase());
      s.gallerySearchHistory.insert(0, v);
      if (s.gallerySearchHistory.length > 8) {
        s.gallerySearchHistory = s.gallerySearchHistory.sublist(0, 8);
      }
    });
  }

  void _clearSearchHistory() {
    SettingsStore.instance.update((s) => s.gallerySearchHistory = []);
    setState(() {});
  }

  void _applySearch(String v) {
    _searchDebounce?.cancel();
    _searchCtl.text = v;
    _searchCtl.selection =
        TextSelection.collapsed(offset: _searchCtl.text.length);
    setState(() => _query = v.trim());
    _resetScroll();
    _saveSearchHistory(v);
  }

  void _cycleColumns() {
    final next = _columns >= 4 ? 2 : _columns + 1;
    setState(() => _columns = next);
    SettingsStore.instance.update((s) => s.galleryColumns = next);
    showTopToast(context, '画廊 $_columns 列');
  }

  // ---------- 瀑布流（日期分组 + 列数 + 快速滚动） ----------

  /// 预计算瀑布流坐标：日期分组、每列卡片 y/高、分组总高。
  /// 与旧 _masonry 完全相同的分配算法（最短列优先），只是先算坐标
  /// 再按窗口挑卡片构建，视觉布局不变。
  void _ensureLayout(List<GenImage> list, double width) {
    if (identical(_layoutList, list) &&
        _layoutCols == _columns &&
        (_layoutWidth - width).abs() < 0.5) {
      return;
    }
    final gap = _columns == 2 ? 10.0 : 8.0;
    final colW = (width - 32 - gap * (_columns - 1)) / _columns;
    final grouped = _sort == 'new' || _sort == 'old';
    // 先分组（保留全量序号给 Hero/详情定位）
    final raw = <(String?, List<(GenImage, int)>)>[];
    for (var i = 0; i < list.length; i++) {
      final img = list[i];
      final label = grouped ? _dateLabel(img.createdAt) : null;
      if (raw.isEmpty || raw.last.$1 != label) {
        raw.add((label, [(img, i)]));
      } else {
        raw.last.$2.add((img, i));
      }
    }
    final sections = <_GallerySection>[];
    var y = 4.0; // SingleChildScrollView 上 padding
    for (final (label, imgs) in raw) {
      final headerH = label == null ? 0.0 : 40.0;
      final cols = List.generate(_columns, (_) => <_GalleryEntry>[]);
      final heights = List.filled(_columns, 0.0);
      for (final (img, idx) in imgs) {
        final aspect =
            (img.height == 0 ? 0.75 : img.width / img.height).clamp(0.45, 1.8);
        var best = 0;
        for (var i = 1; i < _columns; i++) {
          if (heights[i] < heights[best]) best = i;
        }
        final h = colW / aspect;
        cols[best].add(_GalleryEntry(img, idx, heights[best], h));
        heights[best] += h + gap;
      }
      final bodyH = heights.reduce((a, b) => a > b ? a : b);
      sections.add(
          _GallerySection(label, imgs.length, y, headerH, bodyH, cols, gap));
      y += headerH + bodyH;
    }
    _layoutList = list;
    _layoutCols = _columns;
    _layoutWidth = width;
    _layoutSections = sections;
  }

  Widget _galleryBody(List<GenImage> list) {
    return LayoutBuilder(builder: (context, cons) {
      _ensureLayout(list, cons.maxWidth);
      final winTop = _winOffset - 1400;
      final winBottom = _winOffset + cons.maxHeight + 1400;
      final visible = <String>{};
      final children = <Widget>[];
      for (final sec in _layoutSections) {
        final secBottom = sec.y + sec.headerH + sec.bodyH;
        if (secBottom < winTop || sec.y > winBottom) {
          children.add(SizedBox(height: sec.headerH + sec.bodyH));
          continue;
        }
        if (sec.label != null) {
          // 高度与布局预计算的 headerH=40 严格一致，否则窗口进出时跳动
          children.add(SizedBox(
            height: 40,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 12, 2, 8),
              child: Row(children: [
                Text(sec.label!,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: kInk)),
                const SizedBox(width: 6),
                Text('${sec.total} 张',
                    style: TextStyle(fontSize: 12.5, color: kGray)),
              ]),
            ),
          ));
        }
        children.add(SizedBox(
          height: sec.bodyH,
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (var c = 0; c < _columns; c++) ...[
              if (c > 0) SizedBox(width: sec.gap),
              Expanded(
                  child: _columnWindow(sec, c, winTop, winBottom, visible)),
            ],
          ]),
        ));
      }
      _visiblePaths
        ..clear()
        ..addAll(visible);
      // 卡片 key 只留当前窗口的，旧实现只增不减是长会话内存增长源之一
      _cardKeys.removeWhere((path, _) => !visible.contains(path));
      return Stack(children: [
        SingleChildScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 22),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: children),
        ),
        if (list.length > 24) _quickScrollbar(list),
      ]);
    });
  }

  /// 单列窗口：窗口外卡片用等高占位，只构建窗口内的卡片。
  Widget _columnWindow(_GallerySection sec, int col, double winTop,
      double winBottom, Set<String> visible) {
    final entries = sec.cols[col];
    final bodyY = sec.y + sec.headerH;
    final children = <Widget>[];
    var cursor = 0.0;
    for (final e in entries) {
      final top = bodyY + e.y;
      if (top + e.h < winTop || top > winBottom) continue;
      if (e.y > cursor) children.add(SizedBox(height: e.y - cursor));
      visible.add(e.img.path);
      children.add(Padding(
        padding: EdgeInsets.only(bottom: sec.gap),
        child: RepaintBoundary(child: _galleryCard(e.img, e.index)),
      ));
      cursor = e.y + e.h + sec.gap;
    }
    return Column(children: children);
  }

  /// 右侧快速滚动条：拖动按比例跳，气泡显示落点日期。
  Widget _quickScrollbar(List<GenImage> list) {
    return Positioned(
      right: 0,
      top: 8,
      bottom: 8,
      width: 18,
      child: LayoutBuilder(builder: (context, cons) {
        final trackH = cons.maxHeight;
        void jump(double dy) {
          final f = (dy / trackH).clamp(0.0, 1.0);
          final idx = (f * (list.length - 1)).round();
          setState(() {
            _scrubbing = true;
            _scrubLabel = _dateLabel(list[idx].createdAt);
            // 窗口直接对准落点，jump 后首帧就有卡片不露白
            if (_scroll.hasClients) {
              _winOffset = f * _scroll.position.maxScrollExtent;
            }
          });
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scroll.hasClients) {
              _scroll.jumpTo(f * _scroll.position.maxScrollExtent);
            }
          });
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: (d) => jump(d.localPosition.dy),
          onVerticalDragUpdate: (d) => jump(d.localPosition.dy),
          onVerticalDragEnd: (_) => setState(() => _scrubbing = false),
          onVerticalDragCancel: () => setState(() => _scrubbing = false),
          child: ValueListenableBuilder<double>(
            valueListenable: _scrollFractionN,
            builder: (c, f, _) {
              const thumbH = 44.0;
              return Stack(clipBehavior: Clip.none, children: [
                Positioned(
                  right: 4,
                  top: f * (trackH - thumbH),
                  child: Container(
                    width: _scrubbing ? 8 : 5,
                    height: thumbH,
                    decoration: BoxDecoration(
                      color: (_scrubbing ? kBlue : kGray)
                          .withValues(alpha: _scrubbing ? 0.9 : 0.45),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                if (_scrubbing)
                  Positioned(
                    right: 20,
                    top: (f * (trackH - thumbH) + thumbH / 2 - 16)
                        .clamp(0.0, trackH - 32),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: AppColors.cardSolid,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        border: Border.all(color: AppColors.line),
                        boxShadow: AppShadow.md,
                      ),
                      child: Text(_scrubLabel,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: kInk)),
                    ),
                  ),
              ]);
            },
          ),
        );
      }),
    );
  }

  void _dragSelectAt(Offset globalPos) {
    for (final entry in _cardKeys.entries) {
      if (_selected.contains(entry.key)) continue;
      final ctx = entry.value.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final local = box.globalToLocal(globalPos);
      if (local.dx >= 0 &&
          local.dy >= 0 &&
          local.dx <= box.size.width &&
          local.dy <= box.size.height) {
        setState(() => _selected.add(entry.key));
        HapticFeedback.selectionClick();
        break;
      }
    }
  }

  Widget _galleryCard(GenImage img, int index) {
    final selected = _selected.contains(img.path);
    final aspect =
        (img.height == 0 ? 0.75 : img.width / img.height).clamp(0.45, 1.8);
    final isDup = _duplicatePaths.contains(img.path);
    // cacheWidth 与实际显示物理像素对齐：列宽=(屏宽-左右边距16*2-列间距)/列数，
    // 再乘 DPR。旧固定值 420/300/240 在 390pt@3x 下分别欠 522/342/248，
    // 2 列明显发糊；缩略图文件宽同步提到 540（thumb_cache.dart）。
    final mq = MediaQuery.of(context);
    final gapW = _columns == 2 ? 10.0 : 8.0;
    final colW = (mq.size.width - 32 - gapW * (_columns - 1)) / _columns;
    final thumbCacheWidth = (colW * mq.devicePixelRatio).ceil().clamp(160, 720);
    // 徽章收敛：尺寸不再常驻（详情页有），只留一枚功能徽章
    // 每卡只取一次缩略图路径（旧实现 Hero 与 Image 各调一次，
    // build 里双倍同步调用；审计附录2 P2-2 顺带）
    final thumbPath = ThumbCache.instance.thumbPathSync(img.path) ?? img.path;
    final badgeText = [
      if (img.kind == '超分')
        '超分${img.scaleLabel.isEmpty ? '' : ' ${img.scaleLabel}'}'
      else if (img.kind != '文生图')
        img.kind,
      if (img.refCount > 0) '参考 ×${img.refCount}',
    ].join(' · ');
    return GestureDetector(
      key: _cardKeys.putIfAbsent(img.path, () => GlobalKey()),
      onTap: () {
        if (_selecting) {
          setState(() =>
              selected ? _selected.remove(img.path) : _selected.add(img.path));
        } else {
          _openDetail(img);
        }
      },
      // 长按进入多选并可直接拖动滑动多选（拖过即选）
      onLongPressStart: (_) => setState(() {
        _selecting = true;
        _selected.add(img.path);
      }),
      onLongPressMoveUpdate: (d) {
        if (_selecting) _dragSelectAt(d.globalPosition);
      },
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.xl),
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
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: AspectRatio(
            aspectRatio: aspect,
            child: Stack(children: [
              // 占位底色：缩略图解码前不闪白
              Positioned.fill(child: Container(color: AppColors.fillSolid)),
              Positioned.fill(
                child: Hero(
                  tag: 'gallery:$index:${img.path}',
                  createRectTween: galleryHeroRectTween,
                  flightShuttleBuilder:
                      galleryHeroShuttle(FileImage(File(thumbPath))),
                  placeholderBuilder: (c, size, child) =>
                      galleryHeroPlaceholder(AppRadius.lg),
                  child: Image.file(File(thumbPath),
                      fit: BoxFit.cover,
                      cacheWidth: thumbCacheWidth,
                      gaplessPlayback: true,
                      errorBuilder: (c, e, s) => Container(
                            color: AppColors.fillSolid,
                            child: Icon(Icons.broken_image_outlined,
                                color: kGray, size: 28),
                          )),
                ),
              ),
              if (badgeText.isNotEmpty)
                Positioned(
                  left: 8,
                  bottom: 8,
                  child: _cardBadge(badgeText, blue: true),
                ),
              if (isDup)
                Positioned(
                  left: 8,
                  top: _selecting ? 42 : 8,
                  child: _cardBadge('重复', dup: true),
                ),
              if (_selecting)
                Positioned(
                  top: 8,
                  left: 8,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: selected ? kBlue : AppColors.badge,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.check,
                        size: 16, color: selected ? Colors.white : kGray),
                  ),
                ),
              Positioned(
                top: 8,
                right: 8,
                child: Pressable(
                  semanticLabel: img.favorite ? '取消收藏' : '收藏',
                  tooltip: img.favorite ? '取消收藏' : '收藏',
                  onTap: () {
                    setState(() => img.favorite = !img.favorite);
                    _notifyFavoriteChanged();
                  },
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      // 未收藏半透明弱化，已收藏实心蓝
                      color: img.favorite
                          ? kBlue
                          : AppColors.badge.withValues(alpha: 0.62),
                      shape: BoxShape.circle,
                      boxShadow: AppShadow.sm,
                    ),
                    child: Icon(
                      img.favorite ? Icons.favorite : Icons.favorite_border,
                      size: 17,
                      color: img.favorite ? Colors.white : kGray,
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

  Widget _cardBadge(String text, {bool blue = false, bool dup = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: dup ? AppColors.warnBg.withValues(alpha: 0.92) : AppColors.badge,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        text,
        style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: dup
                ? AppColors.warnText
                : blue
                    ? kBlue
                    : kGray),
      ),
    );
  }

  /// 原型三枚下拉胶囊：白底、圆角 99、右侧 chevron；选中非默认时蓝 tint+蓝描边。
  Widget _filterPill(String label, bool active, VoidCallback onTap,
      {int flex = 1}) {
    return Expanded(
      flex: flex,
      child: Pressable(
        semanticLabel: label,
        onTap: onTap,
        child: Container(
          height: 38,
          decoration: BoxDecoration(
            color: active ? kBlue.withOpacity(0.10) : AppColors.cardSolid,
            borderRadius: BorderRadius.circular(AppRadius.pill),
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

  /// 筛选面板：近不透明实底、48 行高、带计数、0 张置灰、当前项浅蓝底、
  /// 可下拉关闭（画廊审计 P0-1/2、P1-13）。
  Future<void> _pickFilter({
    required String title,
    required List<(String, String, int?)> options, // (value, label, count)
    required String current,
    required void Function(String) onPick,
  }) async {
    final picked = await showFrostedPanel<String>(
      context,
      maxHeightFactor: 0.55,
      dragToClose: true,
      opaque: true,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
          child: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                    child: Text(title,
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: kInk)),
                  ),
                  for (final (value, label, count) in options)
                    Builder(builder: (context) {
                      final isCurrent = value == current;
                      final disabled = count == 0 && !isCurrent;
                      return Opacity(
                        opacity: disabled ? 0.38 : 1,
                        child: Container(
                          height: 48,
                          margin: const EdgeInsets.only(bottom: 2),
                          decoration: BoxDecoration(
                            color: isCurrent
                                ? kBlue.withValues(alpha: 0.10)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            onTap: disabled
                                ? null
                                : () => Navigator.pop(context, value),
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              child: Row(children: [
                                Expanded(
                                  child: Text(label,
                                      style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: isCurrent
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          color: isCurrent ? kBlue : kInk)),
                                ),
                                if (count != null)
                                  Text('$count 张',
                                      style: TextStyle(
                                          fontSize: 13, color: kGray)),
                                const SizedBox(width: 8),
                                SizedBox(
                                  width: 20,
                                  child: isCurrent
                                      ? Icon(Icons.check,
                                          color: kBlue, size: 20)
                                      : null,
                                ),
                              ]),
                            ),
                          ),
                        ),
                      );
                    }),
                ]),
          ),
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() => onPick(picked));
      _resetScroll();
    }
  }

  String get _modelLabel => _modelFilter == '全部模型'
      ? '全部模型'
      : kModels
          .firstWhere((m) => m.id == _modelFilter,
              orElse: () => ModelOption(_modelFilter, _modelFilter))
          .label;

  Widget _emptyState() {
    final totallyEmpty = widget.images.isEmpty;
    final (icon, title, message) = totallyEmpty
        ? (Icons.photo_library_outlined, '还没有图片', '去生成第一张吧，或导入已有图片。')
        : _tab == 3
            ? (
                Icons.palette_outlined,
                '还没有收藏的画师作品',
                '画师测试生成的图点爱心收藏后会单独放这里\n已测试画师 ${widget.testedArtistCount} 位'
              )
            : _tab == 2
                ? (Icons.zoom_in, '还没有超分图片', '在详情或功能列表里对图片超分。')
                : _tab == 1
                    ? (Icons.favorite_border, '还没有收藏', '长按主页图片或点卡片爱心收藏。')
                    : (Icons.search_off, '没有符合筛选的图片', '换个关键词或清除筛选再看看。');
    return AppEmptyState(
      icon: icon,
      title: title,
      message: message,
      mascotAsset: totallyEmpty
          ? 'assets/mascot/full.webp'
          : 'assets/mascot/chibi_idle.webp',
      mascotHeight: totallyEmpty ? 280 : 150,
      actionLabel: totallyEmpty ? '去生成' : (_filterActive ? '清除筛选' : null),
      onAction: totallyEmpty
          ? () => Navigator.pop(context)
          : (_filterActive ? _clearFilters : null),
      secondaryLabel: totallyEmpty ? '导入图片' : null,
      onSecondary: totallyEmpty
          ? () async {
              final ok = await widget.onImport();
              if (ok && mounted) setState(() => _tab = 0);
            }
          : null,
    );
  }

  /// 搜索框聚焦且未输入时：最近搜索 + 高频标签快捷词。
  Widget _searchChips() {
    _ensureMeta();
    final history = SettingsStore.instance.settings.gallerySearchHistory;
    final hot = _hotTags.where((t) => !history.contains(t)).toList();
    if (history.isEmpty && hot.isEmpty) return const SizedBox.shrink();
    Widget chip(String label, IconData icon) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Pressable(
            semanticLabel: '搜索 $label',
            onTap: () => _applySearch(label),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.cardSolid,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: AppColors.line),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 13, color: kGray),
                const SizedBox(width: 5),
                Text(label, style: TextStyle(fontSize: 13, color: kInk)),
              ]),
            ),
          ),
        );
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final h in history) chip(h, Icons.history),
          if (history.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Pressable(
                semanticLabel: '清除最近搜索',
                onTap: _clearSearchHistory,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.fill,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.delete_outline, size: 13, color: kGray),
                    const SizedBox(width: 5),
                    Text('清除最近搜索',
                        style: TextStyle(fontSize: 13, color: kGray)),
                  ]),
                ),
              ),
            ),
          for (final t in hot) chip(t, Icons.tag),
        ],
      ),
    );
  }

  Widget _batchAction(IconData icon, String label, VoidCallback? onTap,
      {Color? color}) {
    final c = onTap == null ? kGray.withValues(alpha: 0.4) : (color ?? kInk);
    return Expanded(
      child: Pressable(
        semanticLabel: label,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 22, color: c),
            const SizedBox(height: 3),
            Text(label,
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w500, color: c)),
          ]),
        ),
      ),
    );
  }

  /// 批量任务进度对话框（审计 P1-8）：保存/删除异步分片执行时
  /// 显示已处理/总数，可取消（任务在分片/张间检查取消标志）。
  Future<T?> _runBatchWithProgress<T>({
    required String title,
    required int total,
    required Future<T> Function(void Function(int done, int total) onProgress,
            bool Function() isCancelled)
        task,
  }) async {
    final progress = ValueNotifier<(int, int)>((0, total));
    var cancelled = false;
    var dialogOpen = true;
    BuildContext? dialogContext;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        dialogContext = context;
        return AlertDialog(
          title: Text(title),
          content: ValueListenableBuilder<(int, int)>(
            valueListenable: progress,
            builder: (_, v, __) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(
                  value: v.$2 == 0 ? null : v.$1 / v.$2,
                  color: kBlue,
                ),
                const SizedBox(height: 12),
                Text('已处理 ${v.$1} / ${v.$2} 张'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                cancelled = true;
                Navigator.pop(context);
              },
              child: const Text('取消'),
            ),
          ],
        );
      },
    ).whenComplete(() => dialogOpen = false);
    try {
      return await task(
          (done, t) => progress.value = (done, t), () => cancelled);
    } finally {
      if (dialogOpen && dialogContext?.mounted == true) {
        Navigator.pop(dialogContext!);
      }
      Future<void>.delayed(const Duration(milliseconds: 500), progress.dispose);
    }
  }

  Widget _batchBar(List<GenImage> list) {
    _ensureMeta();
    final dupInList =
        list.where((e) => _duplicatePaths.contains(e.path)).toList();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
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
              child: Text(_selected.length == list.length && list.isNotEmpty
                  ? '全不选'
                  : '全选'),
            ),
            if (dupInList.isNotEmpty)
              TextButton(
                onPressed: () => setState(() {
                  _selected
                    ..clear()
                    ..addAll(dupInList.map((e) => e.path));
                }),
                child: Text('选重复 ${dupInList.length}'),
              ),
            const Spacer(),
            Text(
                _selected.isEmpty
                    ? '长按拖动可滑动多选'
                    : '已选 ${_selected.length} / ${list.length}',
                style: TextStyle(fontSize: 12.5, color: kGray)),
          ]),
          Row(children: [
            _batchAction(
                Icons.favorite_border,
                '收藏',
                _selected.isEmpty
                    ? null
                    : () {
                        for (final e in widget.images) {
                          if (_selected.contains(e.path)) e.favorite = true;
                        }
                        _notifyFavoriteChanged();
                        setState(() {});
                      }),
            _batchAction(
                Icons.download_outlined,
                '保存',
                _selected.isEmpty
                    ? null
                    : () async {
                        // 不做同步 existsSync 预扫：不存在的由原生层
                        // 报错跳过；逐张保存带进度+可取消（审计 P1-8）
                        final paths = _selected.toList();
                        final ok = await _runBatchWithProgress<int>(
                          title: '正在保存到相册',
                          total: paths.length,
                          task: (onProgress, isCancelled) =>
                              SaveExport.saveAllToGallery(paths,
                                  format: SettingsStore
                                      .instance.settings.exportFormat,
                                  quality: SettingsStore
                                      .instance.settings.exportQuality,
                                  onProgress: onProgress,
                                  isCancelled: isCancelled),
                        );
                        if (mounted && ok != null) {
                          showTopToast(context, '已保存 $ok 张到相册');
                        }
                      }),
            _batchAction(
                Icons.archive_outlined,
                '导出',
                _selected.isEmpty
                    ? null
                    : () async {
                        // 流式打包内部跳过不存在文件，不预扫 existsSync
                        final paths = _selected.toList();
                        // 流式打包进度 + 可取消：全选数千张不再全内存
                        // 拼 ZIP，也不再无反馈假死。
                        final progress =
                            ValueNotifier<(int, int)>((0, paths.length));
                        var cancelled = false;
                        var dialogOpen = true;
                        BuildContext? dialogContext;
                        showDialog<void>(
                          context: context,
                          barrierDismissible: false,
                          builder: (context) {
                            dialogContext = context;
                            return AlertDialog(
                              title: const Text('正在导出 ZIP'),
                              content: ValueListenableBuilder<(int, int)>(
                                valueListenable: progress,
                                builder: (_, v, __) => Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    LinearProgressIndicator(
                                      value: v.$2 == 0 ? null : v.$1 / v.$2,
                                      color: kBlue,
                                    ),
                                    const SizedBox(height: 12),
                                    Text('已打包 ${v.$1} / ${v.$2} 张'),
                                  ],
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () {
                                    cancelled = true;
                                    Navigator.pop(context);
                                  },
                                  child: const Text('取消导出'),
                                ),
                              ],
                            );
                          },
                        ).whenComplete(() => dialogOpen = false);
                        try {
                          final done = await SaveExport.exportZip(
                              paths, 'novelai_${paths.length}张.zip',
                              format:
                                  SettingsStore.instance.settings.exportFormat,
                              quality:
                                  SettingsStore.instance.settings.exportQuality,
                              onProgress: (done, total) =>
                                  progress.value = (done, total),
                              isCancelled: () => cancelled);
                          if (dialogOpen && dialogContext?.mounted == true) {
                            Navigator.pop(dialogContext!);
                          }
                          if (mounted && done) {
                            showTopToast(context, '已导出 zip');
                          }
                        } on ExportCancelledException {
                          if (mounted) showTopToast(context, '已取消导出');
                        } catch (e) {
                          if (dialogOpen && dialogContext?.mounted == true) {
                            Navigator.pop(dialogContext!);
                          }
                          if (mounted) {
                            showErrorToast(context, '导出失败：$e',
                                next: '检查存储空间后重试');
                          }
                        } finally {
                          // 对话框退出动画期间仍可能重建，延迟释放。
                          Future<void>.delayed(
                              const Duration(milliseconds: 500),
                              progress.dispose);
                        }
                      }),
            _batchAction(
                Icons.ios_share_outlined,
                '分享',
                _selected.isEmpty
                    ? null
                    : () async {
                        final files =
                            _selected.map((path) => XFile(path)).toList();
                        if (files.isNotEmpty) {
                          try {
                            await SharePlus.instance.share(
                                ShareParams(files: files, text: '水苍玉图片'));
                          } catch (e) {
                            if (mounted) {
                              showErrorToast(context, '分享失败：$e',
                                  next: '文件可能已被删除，刷新画廊后重试');
                            }
                          }
                        }
                      }),
            _batchAction(
                Icons.delete_outline,
                '删除',
                _selected.isEmpty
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
                                  onPressed: () => Navigator.pop(context, true),
                                  child: const Text('删除')),
                            ],
                          ),
                        );
                        if (ok == true) {
                          // 异步分片删文件+进度（审计 P1-8）：旧实现
                          // UI 线程同步 deleteSync 数千文件冻结数秒。
                          // 索引移除在文件删完后一次完成，取消则不删索引
                          // （文件可能已删一部分，下次加载会清掉缺失项）。
                          final paths = _selected.toList();
                          final processed =
                              await _runBatchWithProgress<List<String>>(
                            title: '正在删除',
                            total: paths.length,
                            task: (onProgress, isCancelled) =>
                                deleteFilesChunked(paths,
                                    onProgress: onProgress,
                                    isCancelled: isCancelled),
                          );
                          // 只移除已处理项；取消后未删的保留在画廊
                          if (processed != null && processed.isNotEmpty) {
                            final doneSet = processed.toSet();
                            widget.images
                                .removeWhere((e) => doneSet.contains(e.path));
                            _selected.removeAll(doneSet);
                            if (_selected.isEmpty) _selecting = false;
                            _metaCacheKey = '';
                            widget.onChanged();
                          }
                          if (mounted) setState(() {});
                        }
                      },
                color: AppColors.red),
          ]),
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
          // 头部：标题与选择/关闭同行，计数只留分段控件（不再重复副标题）
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 6),
            child:
                Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(
                child: Text(
                    _selecting
                        ? '已选 ${_selected.length} / ${list.length} 张'
                        : '画廊',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 28,
                        height: 1.15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.56)),
              ),
              if (!totallyEmpty && !_selecting)
                Pressable(
                  semanticLabel: '列数 $_columns 列，点按切换',
                  tooltip: '切换列数',
                  onTap: _cycleColumns,
                  child: Container(
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: AppColors.fill,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.grid_view_outlined, size: 17, color: kGray),
                      const SizedBox(width: 4),
                      Text('$_columns列',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: kInk)),
                    ]),
                  ),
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
                  onChanged: (v) {
                    setState(() => _tab = v);
                    _resetScroll();
                  },
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _headerCollapsedN,
                builder: (c, collapsed, _) => (collapsed && !totallyEmpty)
                    ? Stack(children: [
                        IconButton(
                          tooltip: '展开搜索与筛选',
                          onPressed: () => _headerCollapsed = false,
                          icon: Icon(Icons.tune,
                              color: _filterActive ? kBlue : kGray),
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
                          controller: _searchCtl,
                          focusNode: _searchFocus,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: '搜索提示词、标题或种子',
                            prefixIcon: Icon(Icons.search, color: kGray),
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '清除搜索',
                                    icon: Icon(Icons.cancel,
                                        size: 18, color: kGray),
                                    onPressed: () {
                                      _searchDebounce?.cancel();
                                      setState(() {
                                        _query = '';
                                        _searchCtl.clear();
                                      });
                                      _resetScroll();
                                    },
                                  ),
                            filled: true,
                            fillColor: AppColors.fill,
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 12),
                            constraints:
                                const BoxConstraints.tightFor(height: 40),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              borderSide: BorderSide.none,
                            ),
                            isDense: true,
                          ),
                          onChanged: (v) {
                            // 150ms 防抖（审计 P1-2）：停手才过滤，
                            // 每键不再全量扫描+排序+布局
                            _searchDebounce?.cancel();
                            _searchDebounce =
                                Timer(const Duration(milliseconds: 150), () {
                              if (!mounted) return;
                              setState(() => _query = v.trim());
                              _resetScroll();
                            });
                          },
                          onSubmitted: (v) {
                            _searchDebounce?.cancel();
                            setState(() => _query = v.trim());
                            _resetScroll();
                            _saveSearchHistory(v);
                          },
                        ),
                      ),
                      if (_searchFocus.hasFocus && _query.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _searchChips(),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(children: [
                          _filterPill(_modelLabel, _modelFilter != '全部模型', () {
                            final base = _tabBase;
                            _pickFilter(
                              title: '模型',
                              options: [
                                ('全部模型', '全部模型', base.length),
                                for (final m in kModels)
                                  (
                                    m.id,
                                    m.label,
                                    base.where((e) => e.model == m.id).length
                                  ),
                              ],
                              current: _modelFilter,
                              onPick: (v) => _modelFilter = v,
                            );
                          }, flex: 3),
                          const SizedBox(width: 8),
                          _filterPill(_ratioFilter, _ratioFilter != '全部比例', () {
                            final base = _tabBase;
                            int cnt(String r) =>
                                base.where((e) => e.ratioLabel == r).length;
                            _pickFilter(
                              title: '比例',
                              options: [
                                ('全部比例', '全部比例', base.length),
                                ('竖', '竖图', cnt('竖')),
                                ('方', '方图', cnt('方')),
                                ('横', '横图', cnt('横')),
                                ('长', '长图', cnt('长')),
                              ],
                              current: _ratioFilter,
                              onPick: (v) => _ratioFilter = v,
                            );
                          }, flex: 2),
                          const SizedBox(width: 8),
                          _filterPill(_sortLabels[_sort]!, _sort != 'new', () {
                            _pickFilter(
                              title: '排序',
                              options: [
                                for (final e in _sortLabels.entries)
                                  (e.key, e.value, null),
                              ],
                              current: _sort,
                              onPick: (v) => _sort = v,
                            );
                          }, flex: 3),
                          const SizedBox(width: 8),
                          // 重复检测入口提到筛选行（原只在多选栏里，
                          // 不进多选根本发现不了）；面板带计数。
                          _filterPill(_dupOnly ? '只看重复' : '重复检测', _dupOnly, () {
                            _ensureMeta();
                            final base = _tabBase;
                            final dupCount = base
                                .where((e) => _duplicatePaths.contains(e.path))
                                .length;
                            _pickFilter(
                              title: '重复检测',
                              options: [
                                ('all', '全部图片', base.length),
                                ('dup', '只看重复（保留最新一张外）', dupCount),
                              ],
                              current: _dupOnly ? 'dup' : 'all',
                              onPick: (v) => _dupOnly = v == 'dup',
                            );
                          }, flex: 2),
                        ]),
                      ),
                      if (_filterActive)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 6, 8, 0),
                          child: Row(children: [
                            Text('找到 ${list.length} 张',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: kGray)),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: _clearFilters,
                              icon: const Icon(Icons.filter_alt_off_outlined,
                                  size: 16),
                              label: const Text('清除全部'),
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact),
                            ),
                          ]),
                        ),
                    ]),
            ),
          ),
          Expanded(
            child: list.isEmpty ? _emptyState() : _galleryBody(list),
          ),
        ]),
      ),
      bottomNavigationBar: _selecting ? _batchBar(list) : null,
    );
  }

  void _openDetail(GenImage img) {
    final list = _filtered;
    final index = list.indexOf(img);
    Navigator.push(
      context,
      // 只淡入、不缩放/滑动整页：默认 Material 转场会缩放详情页，
      // 与 Hero 飞行叠加后图片落位再被整页带着「归位」一下。
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 320),
        reverseTransitionDuration: const Duration(milliseconds: 280),
        pageBuilder: (context, animation, secondary) => ImageDetailPage(
          images: list,
          initialIndex: index < 0 ? 0 : index,
          onChanged: () {
            widget.onChanged();
            if (mounted) setState(() {});
          },
          onFavoriteChanged: () {
            _notifyFavoriteChanged();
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
            _metaCacheKey = '';
            widget.onChanged();
            if (mounted) setState(() {});
          },
        ),
        transitionsBuilder: (context, animation, secondary, child) =>
            FadeTransition(
          opacity:
              CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          child: child,
        ),
      ),
    );
  }
}

/// 窗口化瀑布流的预计算坐标（v0.10.1-beta.3）。
class _GalleryEntry {
  final GenImage img;
  final int index;
  final double y; // 分组 body 内 y
  final double h;
  const _GalleryEntry(this.img, this.index, this.y, this.h);
}

class _GallerySection {
  final String? label;
  final int total;
  final double y; // 滚动内容坐标中的分组起点
  final double headerH;
  final double bodyH;
  final List<List<_GalleryEntry>> cols;
  final double gap;
  const _GallerySection(this.label, this.total, this.y, this.headerH,
      this.bodyH, this.cols, this.gap);
}

/// 重复识别（seed+尺寸+正面提示词相同，保留最新一张，其余标重复）
/// 与高频标签词，在 isolate 里算。输入行：
/// (path, seed, width, height, prompt, createdAt)。
(Set<String>, List<String>) _computeGalleryMeta(
    List<(String, int, int, int, String, int)> rows) {
  final groups = <String, List<(String, int)>>{};
  for (final (path, seed, w, h, prompt, createdAt) in rows) {
    if (seed == 0 || prompt.trim().isEmpty) continue;
    final k = '$seed|${w}x$h|${prompt.trim().toLowerCase()}';
    groups.putIfAbsent(k, () => []).add((path, createdAt));
  }
  final dups = <String>{};
  for (final g in groups.values) {
    if (g.length < 2) continue;
    final sorted = [...g]..sort((a, b) => b.$2.compareTo(a.$2));
    for (final e in sorted.skip(1)) {
      dups.add(e.$1);
    }
  }
  final freq = <String, int>{};
  final weightRe = RegExp(r'^-?\d+(?:\.\d+)?::');
  for (final (_, _, _, _, prompt, _) in rows) {
    for (final raw in prompt.split(',')) {
      var t = raw.trim().replaceFirst(weightRe, '');
      if (t.endsWith('::')) t = t.substring(0, t.length - 2).trim();
      t = t.toLowerCase();
      if (t.length < 3 || t.startsWith('artist:')) continue;
      freq[t] = (freq[t] ?? 0) + 1;
    }
  }
  final entries = freq.entries.where((e) => e.value >= 3).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return (dups, entries.take(6).map((e) => e.key).toList());
}
