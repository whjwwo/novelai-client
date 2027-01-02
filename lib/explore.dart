import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';
import 'artist_tray.dart';
import 'app_settings.dart';
import 'booru.dart';
import 'drag_select.dart';
import 'dict.dart';
import 'amenorira.dart';
import 'ecdict.dart';
import 'explore_logic.dart';
import 'json_file_store.dart';
import 'save_export.dart';
import 'tags.dart';

import 'theme.dart';

Color get _kBlue => AppColors.blue; // getter：随深浅色板切换，不快照
Color get _kBlueDark => AppColors.blueDeep; // getter：随深浅色板切换，不快照
Color get _kInk => AppColors.ink; // getter：随深浅色板切换，不快照
Color get _kGray => AppColors.ink2; // getter：随深浅色板切换，不快照
Color get _kBg => AppColors.bg; // getter：随深浅色板切换，不快照
Color get _kCard => AppColors.fillSolid; // getter：随深浅色板切换，不快照


/// 灵感图库图片：优先读离线缓存文件（双站目录分离，见
/// BooruOfflineCache），未命中按站点请求头下载落盘后显示；
/// 失败自动降级 preview→sample→file（详情反之），并记录失败域名。
/// 详情时若只有低档位缓存（如列表看过的 preview），先显示它、
/// 后台下载高档位成功再无缝替换，离线/弱网不白屏等。
class BooruImage extends StatefulWidget {
  final BooruPost post;
  final bool detail;
  final BoxFit fit;
  final int cacheWidth;
  final double? width;
  final double? height;
  const BooruImage({
    super.key,
    required this.post,
    this.detail = false,
    this.fit = BoxFit.cover,
    this.cacheWidth = 600,
    this.width,
    this.height,
  });
  @override
  State<BooruImage> createState() => _BooruImageState();
}

class _BooruImageState extends State<BooruImage> {
  File? _file;
  String? _fileUrl;
  bool _exhausted = false;
  int _gen = 0;
  final Set<String> _bad = {};
  static final Set<String> _logged = {};

  List<String> get _candidates {
    final p = widget.post;
    final raw = widget.detail
        ? [p.sampleUrl, p.fileUrl, p.previewUrl]
        : [p.previewUrl, p.sampleUrl, p.fileUrl];
    final seen = <String>{};
    return [
      for (final u in raw)
        if (u.isNotEmpty && seen.add(u)) u
    ];
  }

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(BooruImage old) {
    super.didUpdateWidget(old);
    if (old.post.id != widget.post.id ||
        old.post.source != widget.post.source ||
        old.detail != widget.detail) {
      _file = null;
      _fileUrl = null;
      _exhausted = false;
      _bad.clear();
      _resolve();
    }
  }

  void _logFail(String url, int idx, int total, Object error) {
    final host = Uri.tryParse(url)?.host ?? '?';
    final key = '${widget.post.source}:${widget.post.id}:$host:$idx';
    if (_logged.add(key)) {
      AppLog.instance.warn('灵感图库',
          '${widget.post.source} 图片加载失败 #$host 档位${idx + 1}/$total ${error.runtimeType}');
    }
  }

  Future<void> _resolve() async {
    final gen = ++_gen;
    final source = widget.post.source;
    final urls = _candidates.where((u) => !_bad.contains(u)).toList();
    if (urls.isEmpty) {
      if (mounted) setState(() => _exhausted = true);
      return;
    }
    // 1) 先查全部档位缓存：最高档位命中直接用；
    //    低档位命中先显示，再后台补高档位。
    var bestCachedIdx = -1;
    File? bestCached;
    for (var i = 0; i < urls.length; i++) {
      final f = await BooruOfflineCache.cachedImage(source, urls[i]);
      if (gen != _gen || !mounted) return;
      if (f != null) {
        bestCachedIdx = i;
        bestCached = f;
        break;
      }
    }
    if (bestCached != null) {
      setState(() {
        _file = bestCached;
        _fileUrl = urls[bestCachedIdx];
        _exhausted = false;
      });
      if (bestCachedIdx == 0 || !widget.detail) return;
    }
    // 2) 下载比已显示缓存更高画质的档位（无缓存时从首选档位起），
    //    失败逐档降级；全失败且无缓存才显示破图。
    int rank(String u) =>
        u == widget.post.fileUrl ? 3 : u == widget.post.sampleUrl ? 2 : 1;
    final cachedRank = bestCachedIdx < 0 ? 0 : rank(urls[bestCachedIdx]);
    final tryUpTo = bestCachedIdx < 0 ? urls.length : bestCachedIdx;
    for (var i = 0; i < tryUpTo; i++) {
      if (bestCached != null && rank(urls[i]) <= cachedRank) continue;
      try {
        final f = await BooruOfflineCache.imageFile(source, urls[i]);
        if (gen != _gen || !mounted) return;
        setState(() {
          _file = f;
          _fileUrl = urls[i];
          _exhausted = false;
        });
        return;
      } catch (e) {
        if (gen != _gen || !mounted) return;
        _logFail(urls[i], i, urls.length, e);
      }
    }
    if (bestCached == null && mounted && gen == _gen) {
      setState(() => _exhausted = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = _file;
    if (f == null) {
      return Container(
        color: _kCard,
        alignment: Alignment.center,
        child: _exhausted
            ? Icon(Icons.broken_image_outlined, color: _kGray)
            : widget.detail
                ? CircularProgressIndicator(
                    color: _kBlue, strokeWidth: 2.5)
                : null,
      );
    }
    final url = _fileUrl ?? '';
    return Image.file(
      f,
      key: ValueKey('${widget.post.source}:$url'),
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      cacheWidth: widget.cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (context, error, stack) {
        // 坏缓存（截断/格式不支持）：删掉并换下一档位，
        // 不在同一文件上死循环。
        _logFail(url, _candidates.indexOf(url), _candidates.length, error);
        if (_bad.add(url)) {
          BooruOfflineCache.evictImage(widget.post.source, url);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            setState(() {
              _file = null;
              _fileUrl = null;
            });
            _resolve();
          });
        }
        return Container(color: _kCard);
      },
    );
  }
}

/// 离线缓存提示条（图库/画师页共用）：网络失败改看缓存时显示。
Widget _offlineCacheBanner() => Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(children: [
        Icon(Icons.cloud_off_outlined, size: 15, color: _kGray),
        SizedBox(width: 7),
        Expanded(
          child: Text('网络不可用，正在看已缓存内容 · 下拉可重试',
              style: TextStyle(fontSize: 12, color: _kGray)),
        ),
      ]),
    );

/// 瀑布流卡片（图库列表与画师专属页共用）：图 + 收藏爱心 + 分级胶囊，
/// 有画师名时图下显示可点画师名，进画师专属页。
class _BooruCard extends StatelessWidget {
  final BooruPost post;
  final String ratingLabel;
  final bool Function(BooruPost) isFavorite;
  final ValueNotifier<int> favTick;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onToggleFavorite;
  final String? artistName;
  final VoidCallback? onArtistTap;
  const _BooruCard({
    required this.post,
    required this.ratingLabel,
    required this.isFavorite,
    required this.favTick,
    required this.onTap,
    this.onLongPress,
    required this.onToggleFavorite,
    this.artistName,
    this.onArtistTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = post;
    return RepaintBoundary(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Stack(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: AspectRatio(
                aspectRatio: p.aspect.clamp(0.4, 2.2),
                child: BooruImage(post: p, cacheWidth: 340),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: Pressable(
                semanticLabel: '收藏切换',
                tooltip: '收藏',
                onTap: onToggleFavorite,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: AppColors.capsule,
                    shape: BoxShape.circle,
                    boxShadow: const [
                      BoxShadow(
                          color: Color(0x1A000000),
                          blurRadius: 6,
                          offset: Offset(0, 2))
                    ],
                  ),
                  child: ValueListenableBuilder<int>(
                    valueListenable: favTick,
                    builder: (_, __, ___) => Icon(
                        isFavorite(p)
                            ? Icons.favorite
                            : Icons.favorite_border,
                        size: 16,
                        color: isFavorite(p) ? _kBlue : _kGray),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.42),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(
                    '$ratingLabel${p.score > 0 ? ' · ★${p.score}' : ''}${p.width > 0 && p.height > 0 ? ' · ${p.width}×${p.height}' : ''}',
                    style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white)),
              ),
            ),
          ]),
        ),
        if (artistName != null && artistName!.isNotEmpty)
          GestureDetector(
            onTap: onArtistTap,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(2, 5, 2, 1),
              child: Row(children: [
                Icon(Icons.palette_outlined, size: 13, color: _kBlue),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(artistName!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _kBlueDark)),
                ),
                Icon(Icons.chevron_right, size: 14, color: _kGray),
              ]),
            ),
          ),
      ]),
    );
  }
}


/// 窗口化瀑布流：只构建 [start,end) 卡片，start 之前用等高占位
/// 顶住滚动高度，刷再久常驻卡片数恒定（≤160），不越刷越卡。
class _MasonryWindow {
  final List<List<BooruPost>> cols;
  final List<double> topHeights;
  const _MasonryWindow(this.cols, this.topHeights);
}

_MasonryWindow masonryWindow(List<BooruPost> posts, int start, int end,
    double colWidth, bool artistRow) {
  final cols = <List<BooruPost>>[[], []];
  final heights = [0.0, 0.0];
  final top = [0.0, 0.0];
  final n = end > posts.length ? posts.length : (end < 0 ? 0 : end);
  for (var idx = 0; idx < n; idx++) {
    final post = posts[idx];
    final i = heights[0] <= heights[1] ? 0 : 1;
    final aspect = post.aspect == 0 ? 0.77 : (post.aspect < 0.4 ? 0.4 : post.aspect > 2.2 ? 2.2 : post.aspect);
    final h = colWidth / aspect + 10 + (artistRow && post.artistTags.isNotEmpty ? 24 : 0);
    heights[i] += h;
    if (idx < start) {
      top[i] += h;
    } else {
      cols[i].add(post);
    }
  }
  return _MasonryWindow(cols, top);
}


/// 随机去重：过滤已展示过的 ID（seen）与当前列表已有 ID（exclude），
/// 批内重复也一并去掉。双站 seen 分开维护，互不影响。
List<BooruPost> freshRandomPosts(
    List<BooruPost> posts, Set<int> seen, Set<int> exclude) {
  final batch = <int>{};
  return posts
      .where((e) =>
          !seen.contains(e.id) && !exclude.contains(e.id) && batch.add(e.id))
      .toList();
}

/// 灵感图库会话快照：画师速测回生图界面后，凭它回到原作品位置
/// （来源/搜索/分级/排序/列表/滚动/详情下标全保留）。
class ExploreSession {
  final String source;
  final Map<String, String> queryBySource;
  final String ratingMax;
  final String sort;
  final int page;
  final List<BooruPost> posts;
  final bool favOnly;
  final double scrollOffset;
  final int detailIndex; // -1 = 只回列表
  // 画师专属页快照：artist 非空时，返回图库后自动重开画师页原位
  final String? artist;
  final List<BooruPost> artistPosts;
  final int artistPage;
  final double artistScroll;
  final int artistDetailIndex; // -1 = 只回画师作品列表
  const ExploreSession({
    required this.source,
    required this.queryBySource,
    required this.ratingMax,
    required this.sort,
    required this.page,
    required this.posts,
    required this.favOnly,
    required this.scrollOffset,
    required this.detailIndex,
    this.artist,
    this.artistPosts = const [],
    this.artistPage = 1,
    this.artistScroll = 0,
    this.artistDetailIndex = -1,
  });
}

class ExplorePage extends StatefulWidget {
  // 一键生图（填入提示词）：带会话快照，生图后可一键返回图库原作品位置
  final void Function(String prompt, ExploreSession session) onUsePrompt;
  final Future<void> Function(Uint8List bytes, String name) onSendImg2Img;
  final Future<void> Function(Uint8List bytes, String name) onSendPrecise;
  final void Function(String artist, ExploreSession session)? onTestArtist;
  final ExploreSession? initialSession;
  // 已生成/测过的画师（normalized 名 -> 次数），标记避免重复测试浪费额度
  final Map<String, int> testedArtists;
  final VoidCallback? onClose; // 保活模式关闭=隐藏不销毁，状态保留
  const ExplorePage({
    super.key,
    required this.onUsePrompt,
    required this.onSendImg2Img,
    required this.onSendPrecise,
    this.onTestArtist,
    this.initialSession,
    this.testedArtists = const {},
    this.onClose,
  });
  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage> {
  final _api = BooruApi();
  final _secure = const FlutterSecureStorage();
  final _search = TextEditingController();
  late final ScrollController _scroll; // 恢复会话时以原滚动位置为初始值，避免先顶后跳
  // 顶部功能区自动折叠：下滑刷图收起留看图空间，上滑/回顶部展开。
  // ValueNotifier 局部刷新，只重建功能区不重建瀑布流。
  final _headerCollapsed = ValueNotifier<bool>(false);
  // 收藏局部刷新：详情页收藏只 bump 此值更新爱心，不 setState 整页，
  // 避免关闭详情动画期间整列瀑布流重建+图片重解码（返回浏览器后关闭很卡根因）
  final _favTick = ValueNotifier<int>(0);
  bool _favDirtyInDetail = false;
  double _lastScrollOffset = 0;
  double _scrollAccum = 0; // 同方向累计位移，滞回防抖
  // 分页渲染：列表越刷越长时只构建前段卡片，滚近底部再扩，
  // 避免全量 Column 构建+网络图同时解码的长帧（进出/滚动卡顿主因）
  int _renderCount = 40;
  int _renderStart = 0;

  String _source = 'danbooru';
  String _ratingMax = 'g';
  Timer? _ratingRefreshTimer; // 分级拖动切换防抖，避免跨段连刷请求
  Timer? _querySaveTimer; // 搜索词记忆防抖落盘
  String _sort = 'new';
  int _page = 1;
  List<BooruPost> _posts = [];
  bool _loading = false;
  bool _loadingMore = false;
  // 请求代次守卫（P1-9）：切站/改搜索/改排序触发新 refresh 后，
  // 旧请求返回不得把另一站帖子写进当前列表或清掉 loading。
  int _fetchGen = 0;
  String? _error;
  bool _offlineCache = false; // 网络失败改看离线缓存
  bool _offlineEnd = false; // 离线缓存已翻完，不再触发加载
  bool _favOnly = false;
  List<TagItem> _suggestions = [];
  bool _suggDismissed = false; // 点×关闭本次补全，继续输入重新出现
  // 双站搜索状态独立保存，切换不串
  final Map<String, String> _queryBySource = {'danbooru': '', 'gelbooru': ''};
  // 随机去重已见池：双站分开，按 查询+分级 签名，换查询自动重置；
  // 刷新/翻页过滤已展示 ID，补抓新一批，池子耗尽才清空重来
  final Map<String, Set<int>> _randomSeen = {
    'danbooru': <int>{},
    'gelbooru': <int>{},
  };
  final Map<String, String> _randomSig = {};

  static const _metaPrefixes = [
    'rating:', 'order:', 'sort:', 'score:', 'id:', 'date:', 'age:',
    'fav:', 'favcount:', 'width:', 'height:', 'ratio:', 'mpixels:',
    'filesize:', 'filetype:', 'status:', 'parent:', 'pool:', 'user:',
    'approver:', 'commenter:', 'noter:', 'tagcount:', 'gentags:',
    'arttags:', 'chartags:', 'copytags:', 'metatags:', 'random:',
  ];

  List<String> _tokens(String text) => text
      .split(RegExp(r'[,\s]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  bool _isMeta(String t) {
    final x = t.startsWith('-') || t.startsWith('~') ? t.substring(1) : t;
    return _metaPrefixes.any((p) => x.toLowerCase().startsWith(p));
  }

  int _countable(String text) =>
      _tokens(text).where((t) => !_isMeta(t)).length;

  /// Danbooru 免费账户 2 标签上限：超出保留前两个计数标签，元标签不占名额。
  String _applyDanLimit(String text, {bool notify = true}) {
    final toks = _tokens(text);
    var kept = 0;
    final out = <String>[];
    var trimmed = false;
    for (final t in toks) {
      if (_isMeta(t)) {
        out.add(t);
      } else if (kept < 2) {
        kept++;
        out.add(t);
      } else {
        trimmed = true;
      }
    }
    if (trimmed && notify) {
      _toast('Danbooru 免费账户最多搜 2 个标签，已保留前两个');
    }
    return out.join(' ');
  }

  String? _danLogin, _danKey, _gelUserId, _gelKey;
  List<BooruPost> _favorites = [];
  List<Map<String, dynamic>> _pendingSync = [];
  Map<String, String> _lastSync = {};
  bool _syncing = false;

  bool _loggedInFor(String source) => source == 'danbooru'
      ? (_danLogin?.isNotEmpty ?? false) && (_danKey?.isNotEmpty ?? false)
      : (_gelUserId?.isNotEmpty ?? false) && (_gelKey?.isNotEmpty ?? false);

  String _accountName(String source) {
    if (!_loggedInFor(source)) return '未登录';
    return source == 'danbooru' ? _danLogin! : 'ID $_gelUserId';
  }

  int _favCount(String source) =>
      _favorites.where((e) => e.source == source).length;

  int _pendingCount(String source) =>
      _pendingSync.where((e) => e['source'] == source).length;

  String _keyTail(String source) {
    final k = source == 'danbooru' ? _danKey : _gelKey;
    if (k == null || k.length < 4) return '••••';
    return '••••${k.substring(k.length - 4)}';
  }

  String _syncText(String source) {
    if (!_loggedInFor(source)) return '未登录 · 收藏仅存本地';
    final pending = _pendingCount(source);
    if (pending > 0) return '$pending 条待同步';
    final t = _lastSync[source];
    if (t == null) return '已登录 · 尚未同步';
    final dt = DateTime.tryParse(t);
    if (dt == null) return '已同步';
    final now = DateTime.now();
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final day =
        dt.year == now.year && dt.month == now.month && dt.day == now.day
            ? '今天'
            : '${dt.month}月${dt.day}日';
    return '已同步 · $day $hh:$mm';
  }

  bool get _loggedIn => _source == 'danbooru'
      ? (_danLogin?.isNotEmpty ?? false) && (_danKey?.isNotEmpty ?? false)
      : (_gelUserId?.isNotEmpty ?? false) && (_gelKey?.isNotEmpty ?? false);

  /// 灵感记忆落盘（beta.18）：双站分级/排序/搜索词分开记，
  /// 收藏视图一并记；切站/改分级/改排序/搜索都走这里。
  void _persistExplore({bool recordHistory = false}) {
    _queryBySource[_source] = _search.text;
    SettingsStore.instance.update((s) {
      s.exploreSource = _source;
      s.setExploreRating(_source, _ratingMax);
      s.setExploreSort(_source, _sort);
      s.setExploreQuery('danbooru', _queryBySource['danbooru'] ?? '');
      s.setExploreQuery('gelbooru', _queryBySource['gelbooru'] ?? '');
      s.exploreFavOnly = _favOnly;
      if (recordHistory) s.addExploreHistory(_source, _search.text);
    });
  }

  void _setFavOnly(bool v) {
    if (_favOnly == v) return;
    setState(() => _favOnly = v);
    _persistExplore();
  }

  @override
  void initState() {
    super.initState();
    _scroll = ScrollController(
        initialScrollOffset: widget.initialSession?.scrollOffset ?? 0);
    final saved = SettingsStore.instance.settings;
    _source = saved.exploreSource;
    _ratingMax = saved.exploreRatingFor(_source);
    _sort = effectiveExploreSort(_source, saved.exploreSortFor(_source));
    _favOnly = saved.exploreFavOnly;
    _queryBySource['danbooru'] = saved.exploreQueryDan;
    _queryBySource['gelbooru'] = saved.exploreQueryGel;
    _search.text = _queryBySource[_source] ?? '';
    final sess = widget.initialSession;
    if (sess != null) {
      _source = sess.source;
      _ratingMax = sess.ratingMax;
      _sort = effectiveExploreSort(_source, sess.sort);
      _page = sess.page;
      _posts = List.of(sess.posts);
      _favOnly = sess.favOnly;
      _renderCount = sess.posts.length < 120 ? 120 : sess.posts.length;
      _renderStart = (_renderCount > 160 ? _renderCount - 160 : 0);
      _queryBySource.addAll(sess.queryBySource);
      _search.text = _queryBySource[_source] ?? '';
    }
    ArtistTrayStore.instance.init();
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final offset = _scroll.offset;
      final delta = offset - _lastScrollOffset;
      _lastScrollOffset = offset;
      if (offset < 60) {
        _scrollAccum = 0;
        if (_headerCollapsed.value) _headerCollapsed.value = false;
      } else if (delta != 0) {
        // 方向改变重置累计；同方向累计超阈值才切换，避免抖动跳变
        if ((_scrollAccum > 0) != (delta > 0)) _scrollAccum = 0;
        _scrollAccum += delta;
        if (_scrollAccum > 90 && offset > 160 && !_headerCollapsed.value) {
          _headerCollapsed.value = true;
          _scrollAccum = 0;
        } else if (_scrollAccum < -70 && _headerCollapsed.value) {
          _headerCollapsed.value = false;
          _scrollAccum = 0;
        }
      }
      if (_scroll.position.pixels >
          _scroll.position.maxScrollExtent - 1400) {
        final total = _favOnly ? _favorites.length : _posts.length;
        if (_renderCount < total) {
          setState(() {
            _renderCount += 40;
            if (_renderCount - _renderStart > 160) _renderStart += 40;
          });
        }
      }
      if (_renderStart > 0 &&
          _scroll.position.pixels < _scroll.position.maxScrollExtent * 0.25) {
        setState(() => _renderStart = (_renderStart > 40 ? _renderStart - 40 : 0));
      }
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600 &&
          !_loadingMore &&
          !_favOnly) {
        _loadMore();
      }
    });
    _init();
  }

  @override
  void dispose() {
    _ratingRefreshTimer?.cancel();
    _querySaveTimer?.cancel();
    _persistExplore();
    _search.dispose();
    _headerCollapsed.dispose();
    _favTick.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // P1-6：收藏走共用 JsonFileStore（串行+原子写+损坏留档回退 bak），
  // 不再损坏即空收藏+下次保存覆盖。
  late final JsonFileStore _favStore = JsonFileStore.provider(() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/booru_favorites.json');
  });

  Future<void> _init() async {
    _danLogin = await _secure.read(key: 'danbooru_login');
    _danKey = await _secure.read(key: 'danbooru_api_key');
    _gelUserId = await _secure.read(key: 'gelbooru_user_id');
    _gelKey = await _secure.read(key: 'gelbooru_api_key');
    // 分段容错：一段脏数据不连坐其它段。
    final favData = (await _favStore.read()).data;
    if (favData is Map) {
      try {
        _favorites = ((favData['favorites'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => BooruPost.fromJson(
                e.map((k, v) => MapEntry('$k', v))))
            .toList();
      } catch (_) {}
      try {
        _pendingSync = ((favData['pending'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.map((k, v) => MapEntry('$k', v)))
            .toList();
      } catch (_) {}
      try {
        _lastSync = ((favData['lastSync'] as Map?) ?? const {})
            .map((k, v) => MapEntry('$k', '$v'));
      } catch (_) {}
    }
    // 恢复会话时不整页 setState（避免瀑布流重建+图片重解码），只局部刷新爱心
    if (mounted) {
      if (widget.initialSession != null) {
        _favTick.value++;
      } else {
        setState(() {});
      }
    }
    final sess = widget.initialSession;
    if (sess != null && (sess.posts.isNotEmpty || sess.artist != null)) {
      // 速测返回：恢复列表/滚动/详情，不重新请求
      // 等淡入过渡结束再开详情，避免过渡+列表解码+详情构建三者叠加卡顿
      Future.delayed(const Duration(milliseconds: 280), () {
        if (!mounted) return;
        if (_scroll.hasClients && sess.scrollOffset > 0) {
          final target =
              sess.scrollOffset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble();
          if ((_scroll.offset - target).abs() > 1) _scroll.jumpTo(target);
        }
        if (sess.artist != null) {
          // 从画师专属页一键生图/测画师返回：重开画师页原位（含详情）
          _openArtist(sess.artist!,
              restorePosts: sess.artistPosts,
              restorePage: sess.artistPage,
              restoreScroll: sess.artistScroll,
              restoreDetailIndex: sess.artistDetailIndex);
        } else if (sess.detailIndex >= 0 &&
            sess.detailIndex < sess.posts.length) {
          final shown = _favOnly
              ? _favorites.where((e) => e.source == _source).toList()
              : _posts;
          if (shown.isNotEmpty) {
            _openDetail(
                shown[sess.detailIndex.clamp(0, shown.length - 1)], shown);
          }
        }
      });
    } else {
      _refresh();
    }
    _retryPending();
    _classifyLocalGel();
  }

  /// 旧版本地收藏/会话恢复的 Gelbooru 帖子未分类（标签全挤常规），
  /// 后台补分类后回填列表与收藏文件，详情分组与画师名随之恢复。
  Future<void> _classifyLocalGel() async {
    bool unclassified(BooruPost p) =>
        p.source == 'gelbooru' &&
        p.artistTags.isEmpty &&
        p.copyrightTags.isEmpty &&
        p.characterTags.isEmpty &&
        p.metaTags.isEmpty &&
        p.generalTags.isNotEmpty;
    final favTargets = _favorites.where(unclassified).toList();
    final postTargets = _posts.where(unclassified).toList();
    if (favTargets.isEmpty && postTargets.isEmpty) return;
    final all = {...favTargets, ...postTargets}.toList();
    final classified = await _api.classifyGelbooruPosts(all,
        apiKey: _gelKey, userId: _gelUserId);
    if (!mounted) return;
    final byId = {for (final p in classified) p.id: p};
    var changed = false;
    List<BooruPost> swap(List<BooruPost> list) => list.map((p) {
          final c = unclassified(p) ? byId[p.id] : null;
          if (c != null && !identical(c, p)) changed = true;
          return c ?? p;
        }).toList();
    _favorites = swap(_favorites);
    _posts = swap(_posts);
    if (!changed) return;
    await _saveFavorites();
    if (mounted) setState(() {});
  }

  Future<void> _saveFavorites() async {
    await _favStore.write({
      'favorites': _favorites.map((e) => e.toJson()).toList(),
      'pending': _pendingSync,
      'lastSync': _lastSync,
    });
  }

  bool _isFav(BooruPost p) =>
      _favorites.any((e) => e.source == p.source && e.id == p.id);

  Future<void> _toggleFavorite(BooruPost p, {bool fromDetail = false}) async {
    final nowFav = !_isFav(p);
    if (nowFav) {
      _favorites.add(p);
    } else {
      _favorites.removeWhere((e) => e.source == p.source && e.id == p.id);
    }
    _favTick.value++;
    if (fromDetail) {
      if (_favOnly) _favDirtyInDetail = true;
    } else if (_favOnly) {
      setState(() {}); // 收藏列表内取消收藏需移除卡片
    }
    await _saveFavorites();
    if (!_loggedIn) {
      _toast(nowFav ? '已收藏到本地（点头像登录后可云同步）' : '已取消本地收藏');
      return;
    }
    try {
      await _api.setFavorite(
        source: p.source,
        postId: p.id,
        favorite: nowFav,
        login: _danLogin,
        apiKey: p.source == 'danbooru' ? _danKey : _gelKey,
        userId: _gelUserId,
      );
      _toast(nowFav ? '已收藏并同步到云端' : '已取消并同步');
    } catch (e) {
      _pendingSync.add({'source': p.source, 'id': p.id, 'favorite': nowFav});
      await _saveFavorites();
      _toast('已存本地，云同步失败已排队稍后重试');
    }
  }

  Future<void> _retryPending() async {
    if (_pendingSync.isEmpty) return;
    final remaining = <Map<String, dynamic>>[];
    for (final op in _pendingSync) {
      try {
        await _api.setFavorite(
          source: op['source'] as String,
          postId: (op['id'] as num).toInt(),
          favorite: op['favorite'] == true,
          login: _danLogin,
          apiKey: op['source'] == 'danbooru' ? _danKey : _gelKey,
          userId: _gelUserId,
        );
      } catch (_) {
        remaining.add(op);
      }
    }
    _pendingSync = remaining;
    if (remaining.isEmpty) {
      _lastSync[_source] = DateTime.now().toIso8601String();
    }
    await _saveFavorites();
    if (remaining.isEmpty && mounted) _toast('收藏云同步已补齐');
  }

  /// 手动同步：先补推待同步收藏，再拉云端收藏合并到本地（双站）。
  Future<void> _manualSync(String source) async {
    if (_syncing) return;
    if (!_loggedInFor(source)) {
      _toast('先登录${source == 'danbooru' ? ' Danbooru' : ' Gelbooru'} 才能同步');
      return;
    }
    setState(() => _syncing = true);
    try {
      await _retryPending();
      var added = 0;
      final cloud = source == 'danbooru'
          ? await _api.fetchDanbooruFavorites(
              login: _danLogin!, apiKey: _danKey!)
          : await _api.fetchGelbooruFavorites(
              userId: _gelUserId!, apiKey: _gelKey!);
      for (final post in cloud) {
        if (!_isFav(post)) {
          _favorites.add(post);
          added++;
        }
      }
      AppLog.instance.info(
          '灵感图库', '$source 云端收藏拉取 ${cloud.length} 张，本地新增 $added 张');
      _lastSync[source] = DateTime.now().toIso8601String();
      await _saveFavorites();
      AppLog.instance.info(
          '灵感图库', '$source 手动同步完成 云端新增=$added 待同步=${_pendingCount(source)}');
      _toast(added > 0 ? '同步完成，云端收藏新增 $added 张' : '同步完成，已是最新');
    } catch (e) {
      showErrorToast(context, '同步失败：$e', next: '检查网络后点同步重试');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<bool> _login(String source, String id, String key) async {
    try {
      await _api.verifyCredentials(
        source: source,
        login: source == 'danbooru' ? id : null,
        apiKey: key,
        userId: source == 'gelbooru' ? id : null,
      );
    } catch (e) {
      showErrorToast(context, '登录验证失败', next: '检查账号与 API Key 后重试');
      return false;
    }
    if (source == 'danbooru') {
      await _secure.write(key: 'danbooru_login', value: id);
      await _secure.write(key: 'danbooru_api_key', value: key);
      _danLogin = id;
      _danKey = key;
    } else {
      await _secure.write(key: 'gelbooru_user_id', value: id);
      await _secure.write(key: 'gelbooru_api_key', value: key);
      _gelUserId = id;
      _gelKey = key;
    }
    AppLog.instance.info('灵感图库', '$source 登录成功');
    if (mounted) setState(() {});
    _toast('${source == 'danbooru' ? 'Danbooru' : 'Gelbooru'} 登录成功');
    if (_source == source) _refresh();
    // 登录后自动同步一次，把云端收藏拉回本地
    _manualSync(source);
    return true;
  }

  Future<void> _logout(String source) async {
    if (source == 'danbooru') {
      await _secure.delete(key: 'danbooru_login');
      await _secure.delete(key: 'danbooru_api_key');
      _danLogin = null;
      _danKey = null;
    } else {
      await _secure.delete(key: 'gelbooru_user_id');
      await _secure.delete(key: 'gelbooru_api_key');
      _gelUserId = null;
      _gelKey = null;
    }
    AppLog.instance.info('灵感图库', '$source 已退出登录（本地收藏保留）');
    if (mounted) setState(() {});
    _toast('已退出登录，本地收藏保留');
    if (_source == source) _refresh();
  }

  Color _siteColor(String source) =>
      source == 'danbooru' ? _kBlue : AppColors.purple;

  Widget _avatar(String source, double size) {
    final logged = _loggedInFor(source);
    final name = _accountName(source);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: logged
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  _siteColor(source),
                  _siteColor(source).withOpacity(0.65)
                ],
              )
            : null,
        color: logged ? null : AppColors.fillSolid,
        border: Border.all(color: AppColors.cardSolid, width: 1.5),
        boxShadow: const [
          BoxShadow(
              color: Color(0x14000000), blurRadius: 6, offset: Offset(0, 2))
        ],
      ),
      child: logged
          ? Text(name.substring(0, 1).toUpperCase(),
              style: TextStyle(
                  fontSize: size * 0.42,
                  fontWeight: FontWeight.w700,
                  color: Colors.white))
          : Icon(Icons.person_outline, size: size * 0.52, color: _kGray),
    );
  }

  /// 顶部账户胶囊：头像 + 用户名/收藏数，未登录引导登录。
  Widget _accountCapsule() {
    final logged = _loggedInFor(_source);
    return Pressable(
      onTap: _openAccountPanel,
      child: Container(
        height: 38,
        padding: const EdgeInsets.fromLTRB(4, 0, 10, 0),
        decoration: BoxDecoration(
          color: AppColors.capsule,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(color: AppColors.line),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0D000000), blurRadius: 6, offset: Offset(0, 2))
          ],
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _avatar(_source, 30),
          const SizedBox(width: 7),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(logged ? _accountName(_source) : '未登录',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _kInk,
                      height: 1.1)),
              Text(
                  logged
                      ? '收藏 ${_favCount(_source)} · ${_syncText(_source).split(' · ').first}'
                      : '点此登录',
                  style: TextStyle(
                      fontSize: 10.5, color: _kGray, height: 1.1)),
            ],
          ),
        ]),
      ),
    );
  }

  void _openAccountPanel() {
    var tab = _source;
    final idC = TextEditingController();
    final keyC = TextEditingController();
    var busy = false;
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '账户',
      barrierColor: Colors.black.withOpacity(0.18),
      transitionDuration: const Duration(milliseconds: 320),
      transitionBuilder: (context, anim, _, child) {
        final curved =
            CurvedAnimation(parent: anim, curve: AppMotion.fluidSpring);
        return FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: Tween(begin: 0.86, end: 1.0).animate(curved),
            alignment: Alignment.topRight,
            child: child,
          ),
        );
      },
      pageBuilder: (dialogContext, _, __) {
        return StatefulBuilder(builder: (context, setLocal) {
          final logged = _loggedInFor(tab);
          final siteName = tab == 'danbooru' ? 'Danbooru' : 'Gelbooru';
          return Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                  16, MediaQuery.of(context).padding.top + 58, 16, 16),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  width: 340,
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.78),
                  decoration: BoxDecoration(
                    color: AppColors.frosted,
                    borderRadius: BorderRadius.circular(AppRadius.panel),
                    border: Border.all(color: AppColors.frostedBorder),
                    boxShadow: AppShadow.lg,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(children: [
                            Text('图库账户',
                                style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: _kInk)),
                            const Spacer(),
                            Pressable(
                              semanticLabel: '关闭',
                              tooltip: '关闭',
                              onTap: () => Navigator.pop(dialogContext),
                              child: Container(
                                width: 30,
                                height: 30,
                                decoration: BoxDecoration(
                                    color: AppColors.fillSolid,
                                    shape: BoxShape.circle),
                                child: Icon(Icons.close,
                                    size: 16, color: _kGray),
                              ),
                            ),
                          ]),
                          const SizedBox(height: 12),
                          DragSegmented<String>(
                            items: const [
                              ('danbooru', 'Danbooru'),
                              ('gelbooru', 'Gelbooru')
                            ],
                            selected: tab,
                            onChanged: (v) => setLocal(() {
                              tab = v;
                              idC.clear();
                              keyC.clear();
                            }),
                          ),
                          const SizedBox(height: 16),
                          Row(children: [
                            _avatar(tab, 46),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                        logged
                                            ? _accountName(tab)
                                            : '$siteName 未登录',
                                        style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                            color: _kInk)),
                                    const SizedBox(height: 2),
                                    Text(
                                        logged
                                            ? 'API Key ${_keyTail(tab)} · 收藏 ${_favCount(tab)} 张'
                                            : (tab == 'danbooru'
                                                ? '匿名可浏览，登录后收藏云同步'
                                                : 'Gelbooru 浏览与收藏都需登录'),
                                        style: TextStyle(
                                            fontSize: 12, color: _kGray)),
                                  ]),
                            ),
                            if (logged)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: _kBlue.withOpacity(0.10),
                                  borderRadius: BorderRadius.circular(AppRadius.pill),
                                ),
                                child: Text('已登录',
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: _kBlue)),
                              ),
                          ]),
                          const SizedBox(height: 14),
                          if (logged) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                color: AppColors.fillSolid.withOpacity(0.6),
                                borderRadius: BorderRadius.circular(AppRadius.lg),
                              ),
                              child: Row(children: [
                                Icon(
                                    _pendingCount(tab) > 0
                                        ? Icons.sync_problem
                                        : Icons.cloud_done_outlined,
                                    size: 17,
                                    color: _kBlue),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(_syncText(tab),
                                      style: TextStyle(
                                          fontSize: 12.5, color: _kInk)),
                                ),
                                TextButton(
                                  onPressed: _syncing
                                      ? null
                                      : () async {
                                          await _manualSync(tab);
                                          setLocal(() {});
                                        },
                                  child: Text(_syncing ? '同步中…' : '手动同步'),
                                ),
                              ]),
                            ),
                            const SizedBox(height: 12),
                            Row(children: [
                              Expanded(
                                child: FilledButton(
                                  style: FilledButton.styleFrom(
                                      backgroundColor: _kBlue,
                                      minimumSize: const Size.fromHeight(44),
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(AppRadius.lg))),
                                  onPressed: () {
                                    Navigator.pop(dialogContext);
                                    setState(() {
                                      _source = tab;
                                      _favOnly = true;
                                    });
                                  },
                                  child: const Text('我的收藏'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(88, 44),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(AppRadius.lg))),
                                onPressed: () async {
                                  final ok = await showDialog<bool>(
                                    context: dialogContext,
                                    builder: (c) => AlertDialog(
                                      title: Text('退出 $siteName？'),
                                      content: const Text(
                                          '本地收藏会保留，云同步暂停。重新登录后可继续同步。'),
                                      actions: [
                                        TextButton(
                                            onPressed: () =>
                                                Navigator.pop(c, false),
                                            child: const Text('取消')),
                                        TextButton(
                                            onPressed: () =>
                                                Navigator.pop(c, true),
                                            child: const Text('退出登录')),
                                      ],
                                    ),
                                  );
                                  if (ok == true) {
                                    await _logout(tab);
                                    setLocal(() {});
                                  }
                                },
                                child: const Text('退出登录'),
                              ),
                            ]),
                          ] else ...[
                            _loginField(
                                idC,
                                tab == 'danbooru' ? '用户名' : 'User ID（数字）',
                                tab == 'danbooru'
                                    ? 'Danbooru 注册用户名'
                                    : 'Gelbooru 账号设置里的数字 ID'),
                            const SizedBox(height: 10),
                            _loginField(
                                keyC,
                                'API Key',
                                tab == 'danbooru'
                                    ? '个人资料 → API Key 里生成'
                                    : 'Options → API Access Credentials',
                                obscure: true),
                            const SizedBox(height: 8),
                            Text(
                                tab == 'danbooru'
                                    ? '获取 Key：登录 danbooru.donmai.us → 头像菜单 Profile → API Key → 新建并复制。'
                                    : '获取 Key：登录 gelbooru.com → My Account → Options → API Access Credentials，User ID 与 Key 一起复制。',
                                style: TextStyle(
                                    fontSize: 12,
                                    height: 1.5,
                                    color: _kGray)),
                            const SizedBox(height: 12),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                  backgroundColor: _kBlue,
                                  minimumSize: const Size.fromHeight(46),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(AppRadius.lg))),
                              onPressed: busy
                                  ? null
                                  : () async {
                                      if (idC.text.trim().isEmpty ||
                                          keyC.text.trim().isEmpty) {
                                        _toast(tab == 'danbooru'
                                            ? '用户名和 API Key 都要填'
                                            : 'User ID 和 API Key 都要填');
                                        return;
                                      }
                                      setLocal(() => busy = true);
                                      final ok = await _login(tab,
                                          idC.text.trim(), keyC.text.trim());
                                      if (ok) keyC.clear();
                                      setLocal(() => busy = false);
                                    },
                              child: Text(busy ? '验证中…' : '登录并验证'),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Text('API Key 只保存在本机安全存储，界面仅显示尾 4 位，日志不记录。',
                              style: TextStyle(fontSize: 12, color: _kGray)),
                        ]),
                  ),
                ),
              ),
            ),
          );
        });
      },
    );
  }

  Widget _loginField(TextEditingController c, String label, String hint,
      {bool obscure = false}) {
    return TextField(
      controller: c,
      obscureText: obscure,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        hintStyle: TextStyle(fontSize: 12, color: AppColors.ink3),
        filled: true,
        fillColor: AppColors.fill,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          borderSide: BorderSide.none,
        ),
        isDense: true,
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    showTopToast(context, msg);
  }

  String get _effectiveQuery => _source == 'danbooru'
      ? _applyDanLimit(_search.text, notify: false)
      : _tokens(_search.text).join(' ');

  // 离线缓存键在 _fetch 内组装：查询/分级/排序/页码（不含凭据）

  /// 网络优先：成功落盘缓存（含标签）；失败改读同查询缓存，
  /// 默认浏览无精确命中时兜底该站最近一页。离线翻页 cacheOnly
  /// 只读缓存，不再反复等网络超时（下拉刷新才重试网络）。
  Future<List<BooruPost>> _fetch(int page, {bool cacheOnly = false}) async {
    // 捕获调用时参数：请求途中切站/改搜索，不能把帖子存进另一站缓存
    final source = _source;
    final query = _effectiveQuery;
    final rating = _ratingMax;
    final sort = effectiveExploreSort(source, _sort);
    final key = 'posts|$query|$rating|$sort|$page';
    if (cacheOnly) {
      final cached = await BooruOfflineCache.loadPosts(source, key);
      if (cached == null) throw Exception('离线缓存已翻完');
      return cached;
    }
    try {
      final posts = await _api.fetchPosts(
        source: source,
        query: query,
        page: page,
        ratingMax: rating,
        sort: sort,
        login: _danLogin,
        apiKey: source == 'danbooru' ? _danKey : _gelKey,
        userId: _gelUserId,
      );
      _offlineCache = false;
      BooruOfflineCache.savePosts(source, key, posts,
          latest: page == 1 && query.isEmpty);
      return posts;
    } catch (e) {
      if ('$e'.contains('需要登录')) rethrow;
      var cached = await BooruOfflineCache.loadPosts(source, key);
      if (cached == null && page == 1 && query.isEmpty) {
        cached = await BooruOfflineCache.loadLatestPosts(source);
      }
      if (cached == null) rethrow;
      _offlineCache = true;
      AppLog.instance.warn(
          '灵感图库', '$source 网络失败，改看离线缓存 ${cached.length} 张（第 $page 页）');
      return cached;
    }
  }


  Set<int> _seenPool([String? source]) {
    final src = source ?? _source;
    final sig = '$_ratingMax|$_effectiveQuery';
    if (_randomSig[src] != sig) {
      _randomSig[src] = sig;
      _randomSeen[src]!.clear();
    }
    return _randomSeen[src]!;
  }

  void _recordSeen(Iterable<BooruPost> posts, [String? source]) {
    final seen = _seenPool(source);
    seen.addAll(posts.map((e) => e.id));
    // 上限防无限增长：超 4000 丢最旧一半（Set 保插入序）
    if (seen.length > 4000) {
      seen.removeAll(seen.take(2000).toList());
    }
  }

  /// 随机抓一批未见过的：过滤后不够就补抓（最多 4 批），
  /// 全是已见说明池子耗尽，清空已见池（保留当前列表排除）重抓一批。
  Future<List<BooruPost>> _fetchRandomFresh(Set<int> exclude) async {
    // 捕获发起站：请求途中切站，已见池不串到另一站（P1-9）。
    final source = _source;
    final seen = _seenPool(source);
    final collected = <BooruPost>[];
    for (var i = 0; i < 4 && collected.length < 24; i++) {
      final posts = await _fetch(1);
      if (posts.isEmpty) break;
      final fresh = freshRandomPosts(posts, seen,
          {...exclude, ...collected.map((e) => e.id)});
      collected.addAll(fresh);
      if (fresh.isEmpty) break;
    }
    if (collected.isEmpty && seen.isNotEmpty) {
      seen.clear();
      final posts = await _fetch(1);
      collected.addAll(freshRandomPosts(posts, seen, exclude));
    }
    _recordSeen(collected, source);
    return collected;
  }

  Future<void> _refresh() async {
    // 代次+快照守卫（P1-9）：新 refresh 使旧请求作废。
    final gen = ++_fetchGen;
    bool stale() => gen != _fetchGen;
    if (_source == 'gelbooru' && !_loggedInFor('gelbooru')) {
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = null;
        _posts = [];
      });
      return;
    }
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _page = 1;
      _offlineEnd = false;
      _renderCount = 40;
      _renderStart = 0;
    });
    try {
      final posts = _sort == 'random'
          ? await _fetchRandomFresh(const {})
          : await _fetch(1);
      if (stale() || !mounted) return;
      if (_sort != 'random') _recordSeen(posts);
      setState(() {
        _posts = posts;
        _loading = false;
      });
    } catch (e) {
      if (stale() || !mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _posts.isEmpty || _offlineEnd) return;
    final gen = _fetchGen;
    bool stale() => gen != _fetchGen;
    setState(() => _loadingMore = true);
    try {
      final more = _sort == 'random' && !_offlineCache
          ? await _fetchRandomFresh(_posts.map((p) => p.id).toSet())
          : await _fetch(_page + 1, cacheOnly: _offlineCache);
      if (stale() || !mounted) return;
      if (_sort != 'random') _recordSeen(more);
      setState(() {
        _page++;
        final seen = _posts.map((p) => p.id).toSet();
        _posts.addAll(more.where((p) => !seen.contains(p.id)));
        _loadingMore = false;
        if (_offlineCache && more.isEmpty) _offlineEnd = true;
      });
    } catch (_) {
      if (stale() || !mounted) return;
      setState(() {
        _loadingMore = false;
        if (_offlineCache) _offlineEnd = true;
      });
    }
  }

  void _onSearchChanged(String value) {
    if (_headerCollapsed.value) _headerCollapsed.value = false;
    _queryBySource[_source] = value;
    _querySaveTimer?.cancel();
    _querySaveTimer =
        Timer(const Duration(milliseconds: 600), _persistExplore);
    _suggDismissed = false;
    // 补全：当前段有实际字符才弹，逗号/空格空段不弹
    final seg = value.split(RegExp(r'[, ]')).last.trim();
    if (seg.isEmpty) {
      setState(() => _suggestions = []);
      return;
    }
    setState(() => _suggestions = searchTags(seg, null).take(6).toList());
    final src = SettingsStore.instance.settings.dictSource;
    Future.wait([
      if (src != 'ffdkj')
        AmenoriraManager.instance.search(seg, null, limit: 12),
      if (src != 'amenorira') DictManager.instance.search(seg, null, limit: 12),
    ]).then((lists) {
      if (!mounted) return;
      final merged = <String, TagItem>{};
      for (final t in _suggestions) {
        merged[t.en] = t;
      }
      for (final rows in lists) {
        for (final t in rows) {
          merged.putIfAbsent(t.en, () => t);
        }
      }
      setState(() => _suggestions = merged.values.take(6).toList());
    });
  }

  @override
  Widget build(BuildContext context) {
    final shown = _favOnly
        ? _favorites.where((p) => p.source == _source).toList()
        : _posts;
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          onPressed: () {
            if (widget.onClose != null) {
              widget.onClose!();
            } else {
              Navigator.pop(context);
            }
          },
          icon: const Icon(Icons.arrow_back_ios_new, size: 19),
        ),
        title: const Text('灵感图库',
            style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.42)),
        toolbarHeight: 56,
        backgroundColor: _kBg,
        elevation: 0,
        foregroundColor: _kInk,
        actions: [
          _accountCapsule(),
          const SizedBox(width: 4),
          Stack(clipBehavior: Clip.none, children: [
            IconButton(
              tooltip: '我的收藏',
              onPressed: () => _setFavOnly(!_favOnly),
              icon: Icon(_favOnly ? Icons.favorite : Icons.favorite_border,
                  color: _favOnly ? _kBlue : _kGray),
            ),
            if (_favCount(_source) > 0)
              Positioned(
                right: 2,
                top: 4,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: _kBlue,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text('${_favCount(_source)}',
                      style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white)),
                ),
              ),
          ]),
          const SizedBox(width: 6),
        ],
      ),
      body: Stack(children: [
        Column(children: [
        ValueListenableBuilder<bool>(
          valueListenable: _headerCollapsed,
          builder: (context, collapsed, _) => AnimatedSize(
            duration: const Duration(milliseconds: 320),
            curve: const Cubic(0.32, 0.72, 0.24, 1),
            alignment: Alignment.topCenter,
            child: collapsed
                ? const SizedBox(width: double.infinity, height: 0)
                : Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: DragSegmented<String>(
            items: const [('danbooru', 'Danbooru'), ('gelbooru', 'Gelbooru')],
            selected: _source,
            onChanged: (v) {
              if (v == _source) return;
              _persistExplore();
              setState(() {
                _source = v;
                final saved = SettingsStore.instance.settings;
                _ratingMax = saved.exploreRatingFor(v);
                _sort = effectiveExploreSort(v, saved.exploreSortFor(v));
                _search.text = _queryBySource[v] ?? '';
                _suggestions = [];
              });
              _persistExplore();
              if (!_favOnly) _refresh();
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: TextField(
            controller: _search,
            decoration: InputDecoration(
              hintText: _source == 'danbooru' ? '搜索 tag（免费账户最多 2 个）' : '搜索 tag（可多个，空格分隔）',
              prefixIcon: Icon(Icons.search, color: _kGray),
              suffixIcon: IconButton(
                tooltip: '搜索',
                icon: Icon(Icons.arrow_forward, color: _kBlue),
                onPressed: () {
                  if (_source == 'danbooru') {
                    _search.text = _applyDanLimit(_search.text);
                  }
                  setState(() => _suggestions = []);
                  _favOnly = false;
                  _persistExplore(recordHistory: true);
                  _refresh();
                },
              ),
              filled: true,
              fillColor: AppColors.fill,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              constraints: const BoxConstraints.tightFor(height: 40),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
                borderSide: BorderSide.none,
              ),
              isDense: true,
            ),
            onChanged: _onSearchChanged,
            onSubmitted: (_) {
              if (_source == 'danbooru') {
                _search.text = _applyDanLimit(_search.text);
              }
              setState(() => _suggestions = []);
              _favOnly = false;
              _persistExplore(recordHistory: true);
              _refresh();
            },
          ),
        ),
        _searchMetaRow(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(children: [
            // 分级等宽分段条占满剩余宽度，排序胶囊固定右侧，
            // 窄屏不再互相挤压/截断；支持点按 + 长按拖动切换。
            Expanded(
              child: DragSegmented<String>(
                height: 34,
                items: const [
                  ('all', '全部'),
                  ('g', '安全'),
                  ('s', '敏感'),
                  ('q', '擦边'),
                  ('e', '露骨'),
                ],
                selected: _ratingMax,
                onChanged: (v) {
                  if (v == _ratingMax) return;
                  setState(() => _ratingMax = v);
                  _favOnly = false;
                  _persistExplore();
                  _ratingRefreshTimer?.cancel();
                  _ratingRefreshTimer =
                      Timer(const Duration(milliseconds: 350), () {
                    if (mounted) _refresh();
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<String>(
              tooltip: '排序',
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.xl)),
              onSelected: (v) {
                setState(() => _sort = v);
                _persistExplore();
                _refresh();
              },
              // Gel 无收藏数排序，不展示假选项（P1-9）。
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'new', child: Text('最新优先')),
                const PopupMenuItem(value: 'score', child: Text('评分优先')),
                if (_source != 'gelbooru')
                  const PopupMenuItem(value: 'fav', child: Text('收藏数优先')),
                const PopupMenuItem(value: 'random', child: Text('随机刷图')),
              ],
              child: Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: _sort == 'random'
                      ? _kBlue.withOpacity(0.10)
                      : AppColors.cardSolid,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                      color: _sort == 'random'
                          ? _kBlue.withOpacity(0.30)
                          : AppColors.line),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                      _sort == 'random'
                          ? Icons.shuffle
                          : Icons.swap_vert,
                      size: 14,
                      color: _sort == 'random' ? _kBlue : _kGray),
                  const SizedBox(width: 3),
                  Text(
                      _sort == 'new'
                          ? '最新'
                          : _sort == 'score'
                              ? '评分'
                              : _sort == 'random'
                                  ? '随机'
                                  : '收藏数',
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: _sort == 'random'
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: _sort == 'random' ? _kBlue : _kInk)),
                  Icon(Icons.expand_more, size: 14, color: _kGray),
                ]),
              ),
            ),
          ]),
        ),
        if (_favOnly || _pendingCount(_source) > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.badge,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(color: AppColors.line),
              ),
              child: Row(children: [
                Icon(_favOnly ? Icons.favorite : Icons.sync_problem,
                    size: 15, color: _kBlue),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                      _favOnly
                          ? '我的收藏 ${_favCount(_source)} 张 · ${_syncText(_source)}'
                          : '${_pendingCount(_source)} 条收藏待同步',
                      style: TextStyle(fontSize: 12.5, color: _kInk)),
                ),
                if (_loggedInFor(_source))
                  GestureDetector(
                    onTap: _syncing ? null : () => _manualSync(_source),
                    child: Text(_syncing ? '同步中…' : '同步',
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _kBlue)),
                  )
                else
                  GestureDetector(
                    onTap: _openAccountPanel,
                    child: Text('登录同步',
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _kBlue)),
                  ),
              ]),
            ),
          ),
        ]),
          ),
        ),
        Expanded(child: _body(shown)),
        ]),
        // 搜索补全悬浮层：紧贴搜索框下沿浮动，不挤压下方内容
        if (_suggestions.isNotEmpty && !_suggDismissed)
          Positioned(
            top: 96,
            left: 16,
            right: 16,
            child: Container(
            decoration: BoxDecoration(
              color: AppColors.capsule,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: AppColors.frostedBorder),
              boxShadow: const [
                BoxShadow(
                    color: Color(0x0F000000),
                    blurRadius: 14,
                    offset: Offset(0, 4)),
                BoxShadow(
                    color: Color(0x2E000000),
                    blurRadius: 48,
                    offset: Offset(0, 22)),
              ],
            ),
            child: Stack(children: [
              ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 4, right: 26),
                child: Column(children: [
              for (final t in _suggestions)
                InkWell(
                  onTap: () {
                    final parts = _search.text.split(RegExp(r'[, ]'));
                    final before = parts.sublist(0, parts.length - 1).join(' ');
                    if (_source == 'danbooru' && _countable(before) >= 2) {
                      _toast('Danbooru 免费账户最多搜 2 个标签，删掉一个再加');
                      setState(() => _suggestions = []);
                      return;
                    }
                    parts[parts.length - 1] = t.en.replaceAll(' ', '_');
                    _search.text = '${parts.join(' ')} ';
                    _search.selection =
                        TextSelection.collapsed(offset: _search.text.length);
                    setState(() => _suggestions = []);
                  },
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    child: Row(children: [
                      Expanded(
                          child: Text(t.en,
                              style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -0.25,
                                  color: _kInk))),
                      Text(t.cn,
                          style: TextStyle(fontSize: 12, color: _kGray)),
                      const SizedBox(width: 8),
                      Text(categoryName(t.category),
                          style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: _kGray)),
                    ]),
                  ),
                ),
                ]),
              ),
              ),
              Positioned(
                top: 6,
                right: 6,
                child: GestureDetector(
                  onTap: () => setState(() => _suggDismissed = true),
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.fill,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.close, size: 13, color: _kGray),
                  ),
                ),
              ),
            ]),
            ),
          ),
      ]),
    );
  }

  Widget _searchMetaRow() {
    final toks = _tokens(_search.text);
    final n = _countable(_search.text);
    final isDan = _source == 'danbooru';
    final over = isDan && n > 2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 7, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: over
                  ? AppColors.orange.withOpacity(0.14)
                  : _kBlue.withOpacity(0.10),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Text(isDan ? '标签 $n/2' : '标签 $n 个',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: over ? AppColors.warnText : _kBlue)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isDan
                  ? '免费账户限 2 个标签，rating:/order: 不占名额，-tag 排除占名额'
                  : '可多标签组合，-tag 排除，rating:/sort: 元标签可用',
              style: TextStyle(fontSize: 12, color: _kGray),
            ),
          ),
        ]),
        if (toks.isEmpty &&
            SettingsStore.instance.settings
                .exploreHistoryFor(_source)
                .isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            Icon(Icons.history, size: 14, color: _kGray),
            for (final h in SettingsStore.instance.settings
                .exploreHistoryFor(_source))
              GestureDetector(
                onTap: () {
                  _search.text = h;
                  _search.selection =
                      TextSelection.collapsed(offset: h.length);
                  _favOnly = false;
                  _persistExplore(recordHistory: true);
                  _refresh();
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.fill,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(color: AppColors.line),
                  ),
                  child: Text(h,
                      style: TextStyle(fontSize: 12, color: _kInk)),
                ),
              ),
            GestureDetector(
              onTap: () {
                SettingsStore.instance.update(
                    (s) => s.exploreHistoryFor(_source).clear());
                setState(() {});
              },
              child: Text('清空',
                  style: TextStyle(fontSize: 12, color: _kGray)),
            ),
          ]),
        ],
        if (toks.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final t in toks)
              GestureDetector(
                onTap: () {
                  final rest = _tokens(_search.text)..remove(t);
                  _search.text = rest.isEmpty ? '' : '${rest.join(' ')} ';
                  _search.selection =
                      TextSelection.collapsed(offset: _search.text.length);
                  setState(() => _suggestions = []);
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: _isMeta(t)
                        ? AppColors.fill
                        : _kBlue.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(color: AppColors.line),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(t,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: _kInk)),
                    const SizedBox(width: 3),
                    Icon(Icons.close, size: 12, color: _kGray),
                  ]),
                ),
              ),
          ]),
        ],
      ]),
    );
  }


  Widget _emptyState(IconData icon, String title, String sub,
      {String? action, VoidCallback? onAction}) {
    return AppEmptyState(
      icon: icon,
      title: title,
      message: sub,
      mascotAsset: 'assets/mascot/chibi_idle.webp',
      mascotHeight: 120,
      actionLabel: action,
      onAction: onAction,
    );
  }

  Widget _body(List<BooruPost> shown) {
    if (!_favOnly && _source == 'gelbooru' && !_loggedInFor('gelbooru')) {
      return _emptyState(Icons.lock_outline, 'Gelbooru 需要登录',
          '该站浏览与收藏都需账号凭据\n点右上角头像，用 User ID + API Key 登录',
          action: '去登录', onAction: _openAccountPanel);
    }
    if (_loading) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator(color: _kBlue),
          SizedBox(height: 12),
          Text('正在加载灵感…', style: TextStyle(fontSize: 12.5, color: _kGray)),
        ]),
      );
    }
    if (_error != null && !_favOnly) {
      final needLogin = _error!.contains('登录');
      return _emptyState(
          needLogin ? Icons.lock_outline : Icons.cloud_off_outlined,
          needLogin ? '需要登录' : '加载失败',
          _error!,
          action: needLogin ? '去登录' : '重试',
          onAction: needLogin ? _openAccountPanel : _refresh);
    }
    if (shown.isEmpty) {
      return _favOnly
          ? _emptyState(
              Icons.favorite_border,
              '还没有收藏',
              _loggedInFor(_source)
                  ? '点卡片或详情里的爱心收藏，云端收藏点「同步」拉取'
                  : '点卡片或详情里的爱心收藏到本地\n点头像登录后可云同步',
              action: _loggedInFor(_source) ? '同步云端收藏' : null,
              onAction: () => _manualSync(_source))
          : _emptyState(Icons.search_off, '没有结果', '换个 tag，或放宽分级再试试');
    }
    // 窗口化瀑布流：只构建最近 160 张，之前等高占位回收
    final colWidth = (MediaQuery.of(context).size.width - 42) / 2;
    final win = masonryWindow(
        shown, _renderStart > shown.length ? shown.length : _renderStart, _renderCount, colWidth, true);
    final cols = win.cols;
    return RefreshIndicator(
      color: _kBlue,
      onRefresh: _refresh,
      child: SingleChildScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 22),
        child: Column(children: [
          if (_offlineCache && !_favOnly) _offlineCacheBanner(),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: Column(children: [
              SizedBox(height: win.topHeights[0]),
              _column(cols[0], shown),
            ])),
            const SizedBox(width: 10),
            Expanded(
                child: Column(children: [
              SizedBox(height: win.topHeights[1]),
              _column(cols[1], shown),
            ])),
          ]),
          if (_loadingMore)
            Padding(
              padding: const EdgeInsets.all(AppSpace.edge),
              child: CircularProgressIndicator(color: _kBlue),
            )
          else if (_offlineCache && _offlineEnd && !_favOnly)
            Padding(
              padding: const EdgeInsets.all(AppSpace.cardPad),
              child: Text('已翻完离线缓存',
                  style: TextStyle(fontSize: 12, color: _kGray)),
            ),
        ]),
      ),
    );
  }

  Widget _column(List<BooruPost> posts, List<BooruPost> shown) {
    return Column(children: [
      for (final p in posts)
        Padding(
          key: ValueKey('card_${p.source}_${p.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: _BooruCard(
            post: p,
            ratingLabel: _ratingLabel(p.rating),
            isFavorite: _isFav,
            favTick: _favTick,
            onTap: () => _openDetail(p, shown),
            onLongPress: () => _cardMenu(p, shown),
            onToggleFavorite: () => _toggleFavorite(p),
            artistName: p.artistTags.isEmpty ? null : p.artistTags.first,
            onArtistTap: p.artistTags.isEmpty
                ? null
                : () => _openArtist(p.artistTags.first),
          ),
        ),
    ]);
  }

  int _testedCount(String artist) => widget.testedArtists[
          artist.toLowerCase().replaceAll(RegExp(r'[_\s]+'), '')] ??
      0;

  String _ratingLabel(String r) {
    switch (r.toLowerCase()) {
      case 'g':
      case 'general':
        return '安全';
      case 's':
      case 'sensitive':
        return '敏感';
      case 'q':
      case 'questionable':
        return '擦边';
      case 'e':
      case 'explicit':
        return '露骨';
      default:
        return r;
    }
  }

  ExploreSession _snapshot(int detailIndex,
      {String? artist,
      List<BooruPost> artistPosts = const [],
      int artistPage = 1,
      double artistScroll = 0,
      int artistDetailIndex = -1}) {
    _queryBySource[_source] = _search.text;
    return ExploreSession(
      source: _source,
      queryBySource: Map.of(_queryBySource),
      ratingMax: _ratingMax,
      sort: _sort,
      page: _page,
      posts: List.of(_favOnly
          ? _favorites.where((e) => e.source == _source).toList()
          : _posts),
      favOnly: _favOnly,
      scrollOffset: _scroll.hasClients ? _scroll.offset : 0,
      detailIndex: detailIndex,
      artist: artist,
      artistPosts: artistPosts,
      artistPage: artistPage,
      artistScroll: artistScroll,
      artistDetailIndex: artistDetailIndex,
    );
  }

  /// 打开画师专属作品页：按当前站机制分离查询（Danbooru/Gelbooru 各自
  /// 凭据与请求头），分级/排序沿用图库当前设置。
  void _openArtist(String artist,
      {List<BooruPost>? restorePosts,
      int restorePage = 1,
      double restoreScroll = 0,
      int restoreDetailIndex = -1}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _ArtistWorksPage(
          artist: artist,
          source: _source,
          ratingMax: _ratingMax,
          sort: _sort,
          danLogin: _danLogin,
          danKey: _danKey,
          gelUserId: _gelUserId,
          gelKey: _gelKey,
          testedArtists: widget.testedArtists,
          isFavorite: _isFav,
          onToggleFavorite: (post) async {
            await _toggleFavorite(post, fromDetail: true);
            return _isFav(post);
          },
          onUsePrompt: widget.onUsePrompt,
          onTestArtist: widget.onTestArtist,
          onSendImg2Img: (bytes, name) async =>
              _sendToHome(widget.onSendImg2Img, bytes, name),
          onSendPrecise: (bytes, name) async =>
              _sendToHome(widget.onSendPrecise, bytes, name),
          onAddToTray: _addToTray,
          resolveArtists: _resolveArtists,
          download: _api.downloadImage,
          onSearchTag: _searchTagFromDetail,
          openArtistPage: _openArtist,
          sessionBuilder: (detailIndex, posts, page, scroll) => _snapshot(-1,
              artist: artist,
              artistPosts: List.of(posts),
              artistPage: page,
              artistScroll: scroll,
              artistDetailIndex: detailIndex),
          restorePosts: restorePosts,
          restorePage: restorePage,
          restoreScroll: restoreScroll,
          restoreDetailIndex: restoreDetailIndex,
        ),
      ),
    );
  }

  /// 详情标签点按加入搜索（画师页详情同走此路，先退回图库列表）。
  void _searchTagFromDetail(String tag) {
    final cur = _search.text.trim();
    var next = cur.isEmpty ? tag : '$cur $tag';
    if (_source == 'danbooru') next = _applyDanLimit(next);
    _search.text = next;
    _queryBySource[_source] = next;
    _favOnly = false;
    _persistExplore(recordHistory: true);
    _refresh();
  }

  /// 画师速测：先带会话快照自动跳回主页，下一帧再填入替换位。
  /// 顺序不能反：主页回调可能弹已测确认框，若在图库页未关时先调，
  /// 随后的 popUntil 会把确认框一并关掉，填入被取消。
  void _testArtist(String artist, int detailIndex) {
    final cb = widget.onTestArtist;
    if (cb == null) return;
    final session = _snapshot(detailIndex);
    Navigator.of(context).popUntil((r) => r.isFirst);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      cb(artist, session);
    });
  }

  /// 一键生图：先带会话快照自动跳回主页，下一帧再填入提示词并打开提示词页。
  /// 此前主页先开提示词页、详情再连 pop 两次，pop 掉的是提示词页+详情，
  /// 只剩图库列表，看起来就是没跳主页。
  void _usePrompt(String prompt, int detailIndex) {
    final session = _snapshot(detailIndex);
    Navigator.of(context).popUntil((r) => r.isFirst);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onUsePrompt(prompt, session);
    });
  }

  /// 图生图/精确参考同理：先回主页，下一帧再设参考并打开对应面板。
  void _sendToHome(
      Future<void> Function(Uint8List bytes, String name) cb,
      Uint8List bytes,
      String name) {
    Navigator.of(context).popUntil((r) => r.isFirst);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      cb(bytes, name);
    });
  }

  Future<void> _addToTray(BooruPost post, String artist) async {
    final added = await ArtistTrayStore.instance.add(ArtistTrayItem(
      name: artist,
      source: post.source,
      previewUrl: post.previewUrl,
      postId: post.id,
      addedAt: DateTime.now().millisecondsSinceEpoch,
    ));
    _toast(added ? '已加入画师托盘：$artist' : '托盘里已有 $artist');
  }

  /// 画师识别：分类后 artistTags 直接可用；分类接口失败等兜底时
  /// 再用本地标签库（amenorira/对照表）从常规标签里识别。
  Future<List<String>> _resolveArtists(BooruPost post) async {
    if (post.artistTags.isNotEmpty) return post.artistTags;
    final found = <String>[];
    for (final t in post.generalTags.take(40)) {
      final rows = await AmenoriraManager.instance.search(t, 1, limit: 5);
      final rows2 = rows.isEmpty
          ? await DictManager.instance.search(t, 1, limit: 5)
          : rows;
      if (rows2.any((r) => r.en.toLowerCase() == t.toLowerCase())) {
        found.add(t);
      }
      if (found.length >= 3) break;
    }
    return found;
  }

  void _cardMenu(BooruPost post, List<BooruPost> shown) async {
    final artists = await _resolveArtists(post);
    if (!mounted) return;
    final idx = shown.indexWhere((e) => e.source == post.source && e.id == post.id);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 10),
          Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.separator,
                  borderRadius: BorderRadius.circular(AppRadius.pill))),
          const SizedBox(height: 8),
          if (artists.isEmpty)
            ListTile(
              leading: Icon(Icons.person_search_outlined, color: _kGray),
              title: Text('未识别到画师标签'),
              subtitle: Text('Gelbooru 标签分类未返回画师，可稍后重试'),
            ),
          for (final a in artists) ...[
            ListTile(
              leading: Icon(Icons.bolt_outlined, color: _kBlue),
              title: Text(_testedCount(a) > 0
                  ? '测这个画师：$a（已测 ×${_testedCount(a)}）'
                  : '测这个画师：$a'),
              subtitle: Text(_testedCount(a) > 0
                  ? '已生成过，重复测试会消耗额度'
                  : '填入提示词替换位，回生图界面'),
              onTap: () {
                Navigator.pop(ctx);
                _testArtist(a, idx);
              },
            ),
            ListTile(
              leading: Icon(Icons.palette_outlined, color: _kInk),
              title: Text('加入画师托盘：$a'),
              onTap: () {
                Navigator.pop(ctx);
                _addToTray(post, a);
              },
            ),
            ListTile(
              leading:
                  Icon(Icons.collections_outlined, color: _kInk),
              title: Text('查看画师全部作品：$a'),
              subtitle: const Text('打开画师专属页，浏览他发布的所有作品'),
              onTap: () {
                Navigator.pop(ctx);
                _openArtist(a);
              },
            ),
          ],
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  void _openDetail(BooruPost p, List<BooruPost> shown) {
    final idx = shown.indexWhere((e) => e.source == p.source && e.id == p.id);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _BooruDetailPage(
          posts: shown,
          initialIndex: idx < 0 ? 0 : idx,
          isFavorite: _isFav,
          onToggleFavorite: (post) async {
            await _toggleFavorite(post, fromDetail: true);
            return _isFav(post);
          },
          onUsePrompt: _usePrompt,
          onSendImg2Img: (bytes, name) async =>
              _sendToHome(widget.onSendImg2Img, bytes, name),
          onSendPrecise: (bytes, name) async =>
              _sendToHome(widget.onSendPrecise, bytes, name),
          onTestArtist: (artist, detailIndex) =>
              _testArtist(artist, detailIndex),
          onAddToTray: _addToTray,
          resolveArtists: _resolveArtists,
          testedArtists: widget.testedArtists,
          download: _api.downloadImage,
          onSearchTag: _searchTagFromDetail,
          onOpenArtist: _openArtist,
        ),
      ),
    ).then((_) {
      // 不整页 setState：爱心已由 _favTick 局部刷新。
      // 仅收藏列表内容变化时，等关闭动画结束再刷新列表，避免动画期重建卡顿。
      if (_favDirtyInDetail) {
        _favDirtyInDetail = false;
        Future<void>.delayed(const Duration(milliseconds: 380), () {
          if (mounted) setState(() {});
        });
      }
    });
  }
}

/// 作品详情：左右滑动切换作品，大图双击/捏合缩放，长按菜单，
/// 信息 chips、标签分组卡片、醒目的「在浏览器打开原作」。
class _BooruDetailPage extends StatefulWidget {
  final List<BooruPost> posts;
  final int initialIndex;
  final bool Function(BooruPost) isFavorite;
  final Future<bool> Function(BooruPost) onToggleFavorite;
  final void Function(String prompt, int detailIndex) onUsePrompt;
  final Future<void> Function(Uint8List bytes, String name) onSendImg2Img;
  final Future<void> Function(Uint8List bytes, String name) onSendPrecise;
  final Future<Uint8List> Function(String url) download;
  final void Function(String tag) onSearchTag;
  final void Function(String artist, int detailIndex) onTestArtist;
  final Future<void> Function(BooruPost post, String artist) onAddToTray;
  final Future<List<String>> Function(BooruPost post) resolveArtists;
  final void Function(String artist) onOpenArtist;
  final Map<String, int> testedArtists;
  const _BooruDetailPage({
    required this.posts,
    required this.initialIndex,
    required this.isFavorite,
    required this.onToggleFavorite,
    required this.onUsePrompt,
    required this.onSendImg2Img,
    required this.onSendPrecise,
    required this.download,
    required this.onSearchTag,
    required this.onTestArtist,
    required this.onAddToTray,
    required this.resolveArtists,
    required this.onOpenArtist,
    this.testedArtists = const {},
  });
  @override
  State<_BooruDetailPage> createState() => _BooruDetailPageState();
}

class _BooruDetailPageState extends State<_BooruDetailPage> {
  late final PageController _pager =
      PageController(initialPage: widget.initialIndex);
  late final ValueNotifier<int> _index =
      ValueNotifier<int>(widget.initialIndex);
  final ValueNotifier<bool> _detailZoomed = ValueNotifier(false);
  final ValueNotifier<int> _favTick = ValueNotifier(0);

  BooruPost get _post => widget.posts[_index.value];

  @override
  void dispose() {
    _pager.dispose();
    _index.dispose();
    _detailZoomed.dispose();
    _favTick.dispose();
    super.dispose();
  }

  void _toast(String msg) => showTopToast(context, msg);

  Future<void> _openOriginal(BooruPost p) async {
    try {
      await SaveExport.openUrl(p.pageUrl);
      AppLog.instance.info('灵感图库', '浏览器打开 ${p.source} 原作 #${p.id}');
    } catch (_) {
      Clipboard.setData(ClipboardData(text: p.pageUrl));
      _toast('打不开浏览器，链接已复制');
    }
  }

  Future<void> _saveToGallery(BooruPost p) async {
    _toast('正在下载原图…');
    try {
      final url = p.fileUrl.isNotEmpty ? p.fileUrl : p.sampleUrl;
      final bytes = await widget.download(url);
      final ext = url.toLowerCase().contains('.png') ? 'png' : 'jpg';
      final tmp = File(
          '${Directory.systemTemp.path}/${p.source}_${p.id}.$ext');
      await tmp.writeAsBytes(bytes);
      await SaveExport.saveToGallery(tmp.path);
      _toast('已保存到相册');
    } catch (e) {
      showErrorToast(context, '保存失败：$e', next: '检查存储空间后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: _kInk,
        titleSpacing: 0,
        title: ValueListenableBuilder<int>(
          valueListenable: _index,
          builder: (_, i, __) {
            final p = widget.posts[i];
            final dan = p.source == 'danbooru';
            return Row(children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (dan ? _kBlue : AppColors.purple)
                      .withOpacity(0.12),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(dan ? 'Danbooru' : 'Gelbooru',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: dan ? _kBlueDark : AppColors.purple)),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text('#${p.id}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              Text('${i + 1} / ${widget.posts.length}',
                  style: TextStyle(fontSize: 12, color: _kGray)),
            ]);
          },
        ),
        actions: [
          ValueListenableBuilder<int>(
            valueListenable: _index,
            builder: (_, i, __) {
              final p = widget.posts[i];
              return ValueListenableBuilder<int>(
                valueListenable: _favTick,
                builder: (_, __, ___) {
                  final favNow = widget.isFavorite(p);
                  return IconButton(
                tooltip: favNow ? '取消收藏' : '收藏',
                onPressed: () async {
                  await widget.onToggleFavorite(p);
                  _favTick.value++; // 只刷新爱心，不重建 PageView
                },
                icon: Icon(favNow ? Icons.favorite : Icons.favorite_border,
                    color: favNow ? _kBlue : _kGray),
                  );
                },
              );
            },
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_horiz, color: _kInk),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.xl)),
            onSelected: (v) {
              final p = _post;
              if (v == 'open') _openOriginal(p);
              if (v == 'copy') {
                Clipboard.setData(ClipboardData(text: p.pageUrl));
                _toast('作品链接已复制');
              }
              if (v == 'save') _saveToGallery(p);
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 'open',
                  child: Row(children: [
                    Icon(Icons.open_in_new, size: 18, color: _kInk),
                    SizedBox(width: 10),
                    Text('在浏览器打开原作'),
                  ])),
              PopupMenuItem(
                  value: 'copy',
                  child: Row(children: [
                    Icon(Icons.link, size: 18, color: _kInk),
                    SizedBox(width: 10),
                    Text('复制作品链接'),
                  ])),
              PopupMenuItem(
                  value: 'save',
                  child: Row(children: [
                    Icon(Icons.download_outlined, size: 18, color: _kInk),
                    SizedBox(width: 10),
                    Text('保存原图到相册'),
                  ])),
            ],
          ),
        ],
      ),
      body: ValueListenableBuilder<bool>(
        valueListenable: _detailZoomed,
        builder: (c, zoomed, child) => PageView.builder(
        // 放大时禁用翻页，单指拖动平移看图；未放大左右滑切换作品
        physics: zoomed
            ? const NeverScrollableScrollPhysics()
            : const PageScrollPhysics(),
        controller: _pager,
        itemCount: widget.posts.length,
        onPageChanged: (i) => _index.value = i,
        itemBuilder: (_, i) => _DetailBody(
          key: ValueKey('${widget.posts[i].source}_${widget.posts[i].id}'),
          post: widget.posts[i],
          isFavorite: widget.isFavorite(widget.posts[i]),
          onToggleFavorite: () =>
              widget.onToggleFavorite(widget.posts[i]),
          onUsePrompt: (prompt) => widget.onUsePrompt(prompt, i),
          onSendImg2Img: widget.onSendImg2Img,
          onSendPrecise: widget.onSendPrecise,
          download: widget.download,
          onSearchTag: widget.onSearchTag,
          onOpenOriginal: () => _openOriginal(widget.posts[i]),
          onSaveToGallery: () => _saveToGallery(widget.posts[i]),
          onTestArtist: (artist) => widget.onTestArtist(artist, i),
          onAddToTray: (artist) => widget.onAddToTray(widget.posts[i], artist),
          resolveArtists: () => widget.resolveArtists(widget.posts[i]),
          onOpenArtist: widget.onOpenArtist,
          testedArtists: widget.testedArtists,
          onZoomChanged: (z) => _detailZoomed.value = z,
        ),
        ),
      ),
    );
  }
}

class _DetailBody extends StatefulWidget {
  final BooruPost post;
  final bool isFavorite;
  final Future<bool> Function() onToggleFavorite;
  final void Function(String prompt) onUsePrompt;
  final Future<void> Function(Uint8List bytes, String name) onSendImg2Img;
  final Future<void> Function(Uint8List bytes, String name) onSendPrecise;
  final Future<Uint8List> Function(String url) download;
  final void Function(String tag) onSearchTag;
  final VoidCallback onOpenOriginal;
  final VoidCallback onSaveToGallery;
  final void Function(String artist) onTestArtist;
  final Future<void> Function(String artist) onAddToTray;
  final Future<List<String>> Function() resolveArtists;
  final void Function(String artist) onOpenArtist;
  final Map<String, int> testedArtists;
  final ValueChanged<bool>? onZoomChanged;
  const _DetailBody({
    super.key,
    required this.post,
    required this.isFavorite,
    required this.onToggleFavorite,
    required this.onUsePrompt,
    required this.onSendImg2Img,
    required this.onSendPrecise,
    required this.download,
    required this.onSearchTag,
    required this.onOpenOriginal,
    required this.onSaveToGallery,
    required this.onTestArtist,
    required this.onAddToTray,
    required this.resolveArtists,
    required this.onOpenArtist,
    this.testedArtists = const {},
    this.onZoomChanged,
  });
  @override
  State<_DetailBody> createState() => _DetailBodyState();
}

class _DetailBodyState extends State<_DetailBody> {
  // 复制包含项/去审查读记忆（beta.18），拨动即落盘，翻页重进不重置
  late bool _inclArtist =
      SettingsStore.instance.settings.exploreInclArtist;
  late bool _inclCopyright =
      SettingsStore.instance.settings.exploreInclCopyright;
  late bool _inclMeta = SettingsStore.instance.settings.exploreInclMeta;
  late bool _stripCensor =
      SettingsStore.instance.settings.exploreStripCensor;
  bool _metaExpanded = false; // 元数据组默认折叠
  late bool _fav = widget.isFavorite;
  Map<String, String> _cn = {};
  Map<String, String> _cnAmenorira = {};
  late List<String> _artists = widget.post.artistTags;
  bool _busy = false;
  final _zoom = TransformationController();
  final ValueNotifier<bool> _zoomed = ValueNotifier(false);
  TapDownDetails? _doubleTapPos;
  Size _zoomViewport = Size.zero;
  // 原始指针追踪捏合：详情图嵌在纵向 ListView + 横向 PageView 里，
  // InteractiveViewer 的缩放手势会被两个滚动容器的拖动手势抢走竞技场，
  // 且 _zoomed 变化重建列表会中途打断手势——双指捏合触发不了的根因。
  // 改用 Listener 原始指针事件手动算缩放/平移，绕开竞技场；第二根
  // 手指落下即锁定滚动与翻页。
  final Map<int, Offset> _pointers = {};
  double _pinchStartDist = 0;
  Offset _pinchStartFocal = Offset.zero;
  Matrix4 _pinchStartMatrix = Matrix4.identity();
  Offset? _panLast;

  void _onPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 2) {
      final pts = _pointers.values.toList();
      _pinchStartDist = (pts[0] - pts[1]).distance;
      _pinchStartFocal = (pts[0] + pts[1]) / 2;
      _pinchStartMatrix = _zoom.value.clone();
      _panLast = null;
      _setZoomed(true); // 立即锁定 ListView 滚动与 PageView 翻页
    } else if (_pointers.length == 1 && _zoomed.value) {
      _panLast = e.localPosition;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length >= 2 && _pinchStartDist > 0) {
      final pts = _pointers.values.take(2).toList();
      final dist = (pts[0] - pts[1]).distance;
      final focal = (pts[0] + pts[1]) / 2;
      final startScale = _pinchStartMatrix.getMaxScaleOnAxis();
      var target = startScale * dist / _pinchStartDist;
      target = target.clamp(1.0, 4.0);
      final ratio = target / startScale;
      // 以捏合中心为锚缩放，并跟随中心移动
      final m = Matrix4.identity()
        ..translate(focal.dx, focal.dy)
        ..scale(ratio)
        ..translate(-_pinchStartFocal.dx, -_pinchStartFocal.dy)
        ..multiply(_pinchStartMatrix);
      _zoom.value = m;
    } else if (_pointers.length == 1 && _zoomed.value && _panLast != null) {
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
    if (_pointers.length == 1 && _zoomed.value) {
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

  void _setZoomed(bool z) {
    if (z != _zoomed.value) {
      _zoomed.value = z;
      widget.onZoomChanged?.call(z);
    }
  }

  void _resetZoom() {
    _zoom.value = Matrix4.identity();
    _setZoomed(false);
  }

  void _clampZoom() {
    final m = _zoom.value;
    final scale = m.getMaxScaleOnAxis();
    if (!scale.isFinite || scale <= 0) {
      AppLog.instance.warn('灵感图库', '详情缩放矩阵异常 scale=$scale，已复位');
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

  @override
  void initState() {
    super.initState();
    final p = widget.post;
    final allTags = [
      ...p.artistTags,
      ...p.copyrightTags,
      ...p.characterTags,
      ...p.generalTags,
      ...p.metaTags,
    ];
    if (_artists.isEmpty) {
      widget.resolveArtists().then((a) {
        if (mounted && a.isNotEmpty) setState(() => _artists = a);
      });
    }
    Future.wait([
      DictManager.instance.translate(allTags),
      AmenoriraManager.instance.translate(allTags),
    ]).then((maps) {
      if (!mounted) return;
      // amenorira 译名优先覆盖；角色只用 amenorira，画师不译（防错译）
      setState(() {
        _cnAmenorira = maps[1];
        _cn = {...maps[0], ...maps[1]};
      });
    });
  }

  @override
  void dispose() {
    _zoom.dispose();
    _zoomed.dispose();
    super.dispose();
  }

  int _testedOf(String artist) => widget.testedArtists[
          artist.toLowerCase().replaceAll(RegExp(r'[_\s]+'), '')] ??
      0;

  (String, int) _assembleCounted() {
    final p = widget.post;
    final parts = <String>[
      ...p.characterTags,
      // Gelbooru 画师混在常规标签里：包含画师时去掉裸名，只留 artist: 形式，
      // 保证一键生图带画师标签、生成后能记录已测画师
      ...p.generalTags.where((t) => !_inclArtist || !_artists.contains(t)),
      if (_inclArtist)
        for (final a in _artists) 'artist:$a',
      if (_inclCopyright) ...p.copyrightTags,
      if (_inclMeta) ...p.metaTags,
    ];
    // rating: 必删；审查标签按「去除审查标签」开关删（默认开）
    final (kept, removed) =
        stripCensorTags(parts, stripCensor: _stripCensor);
    return (kept.join(', '), removed);
  }

  void _persistIncl() {
    SettingsStore.instance.update((s) {
      s.exploreInclArtist = _inclArtist;
      s.exploreInclCopyright = _inclCopyright;
      s.exploreInclMeta = _inclMeta;
      s.exploreStripCensor = _stripCensor;
    });
  }

  void _toast(String msg) => showTopToast(context, msg);

  Future<void> _send(bool precise) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final url = widget.post.sampleUrl.isNotEmpty
          ? widget.post.sampleUrl
          : widget.post.fileUrl;
      final bytes = await widget.download(url);
      final name = '${widget.post.source}_${widget.post.id}.jpg';
      // 回主页与开面板由图库页 _sendToHome 统一处理，这里不再 pop，
      // 否则会把主页刚打开的面板关掉。
      if (precise) {
        await widget.onSendPrecise(bytes, name);
      } else {
        await widget.onSendImg2Img(bytes, name);
      }
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggleZoom() {
    if (_zoomed.value) {
      _resetZoom();
    } else {
      final pos = _doubleTapPos?.localPosition ?? Offset.zero;
      _zoom.value = Matrix4.identity()
        ..translate(-pos.dx * 1.5, -pos.dy * 1.5)
        ..scale(2.5);
      _clampZoom(); // 钳制平移，图不被推出屏外
    }
  }

  void _longPressMenu() {
    if (_pointers.length > 1 || _zoomed.value) return; // 捏合/放大中不弹菜单
    final p = widget.post;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 10),
          Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.separator,
                  borderRadius: BorderRadius.circular(AppRadius.pill))),
          const SizedBox(height: 8),
          ListTile(
            leading: Icon(Icons.open_in_new, color: _kBlue),
            title: const Text('在浏览器打开原作'),
            onTap: () {
              Navigator.pop(ctx);
              widget.onOpenOriginal();
            },
          ),
          ListTile(
            leading: Icon(Icons.download_outlined, color: _kInk),
            title: const Text('保存原图到相册'),
            onTap: () {
              Navigator.pop(ctx);
              widget.onSaveToGallery();
            },
          ),
          ListTile(
            leading: Icon(Icons.link, color: _kInk),
            title: const Text('复制作品链接'),
            onTap: () {
              Navigator.pop(ctx);
              Clipboard.setData(ClipboardData(text: p.pageUrl));
              _toast('作品链接已复制');
            },
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  String _ratingText(String r) {
    switch (r.toLowerCase()) {
      case 'g':
      case 'general':
        return '安全';
      case 's':
      case 'sensitive':
        return '敏感';
      case 'q':
      case 'questionable':
        return '擦边';
      case 'e':
      case 'explicit':
        return '露骨';
      default:
        return r;
    }
  }

  String _createdText(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    final now = DateTime.now();
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return '今天 $hh:$mm';
    }
    if (dt.year == now.year) return '${dt.month}月${dt.day}日 $hh:$mm';
    return '${dt.year}年${dt.month}月${dt.day}日';
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.post;
    final dan = p.source == 'danbooru';
    final created = _createdText(p.createdAt);
    return ValueListenableBuilder<bool>(
      valueListenable: _zoomed,
      builder: (c, zoomed, child) => Column(children: [
        Expanded(
          child: ListView(
        // 放大时锁定列表滚动，单指平移看图不与滚动抢手势
        physics: zoomed
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        children: [
          // 大图：按作品真实宽高比自适应完整显示（横图横排/竖图竖排，
          // 不裁切不变形）；沉浸式缩放同主页修复实现——viewer 不随状态
          // 重建、panEnabled 恒开、矩阵钳制、放大锁定翻页与滚动防卡死。
          LayoutBuilder(builder: (c, cons) {
            final aspect = p.aspect.clamp(0.4, 2.2);
            final maxH = (MediaQuery.sizeOf(context).height * 0.62)
                .clamp(280.0, 680.0);
            var w = cons.maxWidth;
            var h = w / aspect;
            if (h > maxH) {
              h = maxH;
              w = h * aspect;
            }
            _zoomViewport = Size(w, h);
            return Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.float),
                child: Container(
                  width: w,
                  height: h,
                  color: _kCard,
                  child: Stack(children: [
                    Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: _onPointerDown,
                      onPointerMove: _onPointerMove,
                      onPointerUp: _onPointerUp,
                      onPointerCancel: _onPointerUp,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onDoubleTapDown: (d) => _doubleTapPos = d,
                        onDoubleTap: _toggleZoom,
                        onLongPress: _longPressMenu,
                        child: AnimatedBuilder(
                          animation: _zoom,
                          builder: (c, child) => Transform(
                            transform: _zoom.value,
                            child: child,
                          ),
                          child: BooruImage(
                            post: p,
                            detail: true,
                            fit: BoxFit.cover,
                            width: w,
                            height: h,
                            cacheWidth: 1080,
                          ),
                        ),
                      ),
                    ),
                    if (zoomed)
                      Positioned(
                        right: 10,
                        top: 10,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _resetZoom,
                          child: Container(
                            height: 34,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 13),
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
                                    color: _kInk)),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            );
          }),
        const SizedBox(height: 6),
        Center(
          child: Text('双击 / 捏合缩放 · 长按菜单 · 左右滑切换作品',
              style: TextStyle(fontSize: 12, color: AppColors.ink3)),
        ),
        const SizedBox(height: 12),
        // 信息区
        Wrap(spacing: 7, runSpacing: 7, children: [
          _infoChip(Icons.photo_size_select_large_outlined,
              '${p.width}×${p.height}'),
          _infoChip(Icons.star_border, '评分 ${p.score}'),
          if (dan) _infoChip(Icons.favorite_border, '收藏 ${p.favCount}'),
          _infoChip(Icons.shield_outlined, _ratingText(p.rating)),
          if (created.isNotEmpty)
            _infoChip(Icons.schedule_outlined, created),
        ]),
        const SizedBox(height: 12),
        // 一键跳转原作（醒目）+ 复制链接
        Row(children: [
          Expanded(
            child: FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.blueTint,
                foregroundColor: _kBlueDark,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15)),
              ),
              onPressed: widget.onOpenOriginal,
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(
                  '在浏览器打开原作 · ${dan ? 'danbooru.donmai.us' : 'gelbooru.com'}',
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(width: 9),
          IconButton.filledTonal(
            style: IconButton.styleFrom(
              backgroundColor: AppColors.cardSolid,
              foregroundColor: _kInk,
              minimumSize: const Size(46, 46),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(15),
                  side: BorderSide(color: AppColors.line)),
            ),
            tooltip: '复制作品链接',
            onPressed: () {
              Clipboard.setData(ClipboardData(text: p.pageUrl));
              _toast('作品链接已复制');
            },
            icon: const Icon(Icons.link, size: 19),
          ),
        ]),
        if (_artists.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final a in _artists)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                        backgroundColor: _testedOf(a) > 0 ? _kGray : _kBlue,
                        minimumSize: const Size.fromHeight(46),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15))),
                    onPressed: () => widget.onTestArtist(a),
                    icon: const Icon(Icons.bolt, size: 18),
                    label: Text(
                        _testedOf(a) > 0
                            ? '已测 ×${_testedOf(a)} · 再测：$a'
                            : '测这个画师：$a',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13.5, fontWeight: FontWeight.w600)),
                  ),
                ),
                const SizedBox(width: 9),
                IconButton.filledTonal(
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.cardSolid,
                    foregroundColor: _kInk,
                    minimumSize: const Size(46, 46),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(15),
                        side: BorderSide(color: AppColors.line)),
                  ),
                  tooltip: '加入画师托盘',
                  onPressed: () => widget.onAddToTray(a),
                  icon: const Icon(Icons.palette_outlined, size: 19),
                ),
                const SizedBox(width: 9),
                IconButton.filledTonal(
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.blueTint,
                    foregroundColor: _kBlueDark,
                    minimumSize: const Size(46, 46),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(15),
                        side: BorderSide(color: AppColors.line)),
                  ),
                  tooltip: '查看画师全部作品',
                  onPressed: () => widget.onOpenArtist(a),
                  icon: const Icon(Icons.collections_outlined, size: 19),
                ),
              ]),
            ),
        ],
        const SizedBox(height: 16),
        // 标签分组卡片
        Container(
          padding: const EdgeInsets.fromLTRB(14, 13, 14, 4),
          decoration: BoxDecoration(
            color: AppColors.cardSolid,
            borderRadius: BorderRadius.circular(AppRadius.cardXl),
            border: Border.all(color: AppColors.line),
          ),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text('标签',
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: _kInk)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text('点画师看全部作品 · 其他标签点按搜索',
                        style: TextStyle(fontSize: 12, color: _kGray)),
                  ),
                ]),
                if (countCensorTags(p.generalTags) +
                        countCensorTags(p.metaTags) >
                    0) ...[
                  const SizedBox(height: 6),
                  Text(
                      _stripCensor
                          ? '审查标签 ${countCensorTags(p.generalTags) + countCensorTags(p.metaTags)} 个，复制/一键生图时已去除（删除线）'
                          : '审查标签 ${countCensorTags(p.generalTags) + countCensorTags(p.metaTags)} 个，将原样带入（底栏可开去除）',
                      style: TextStyle(
                          fontSize: 12, color: AppColors.warnText)),
                ],
                const SizedBox(height: 10),
                _group('角色', p.characterTags, AppColors.catCharacter,
                    cnMap: _cnAmenorira),
                _group('版权', p.copyrightTags, AppColors.catCopyright),
                _group('画师', p.artistTags, AppColors.catArtist,
                    onTagTap: widget.onOpenArtist, cnMap: const {}),
                _group('常规', p.generalTags, _kBlue),
                _group('元数据', p.metaTags, AppColors.catMeta,
                    collapsible: true),
              ]),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _actionBtn(Icons.image_outlined, '图生图',
              _busy ? null : () => _send(false))),
          const SizedBox(width: 9),
          Expanded(child: _actionBtn(Icons.center_focus_strong_outlined,
              '精确参考', _busy ? null : () => _send(true))),
        ]),
        const SizedBox(height: 9),
        Row(children: [
          Expanded(
              child: _actionBtn(
                  _fav ? Icons.favorite : Icons.favorite_border,
                  _fav ? '已收藏' : '收藏', () async {
            final v = await widget.onToggleFavorite();
            if (mounted) setState(() => _fav = v);
          }, active: _fav)),
          const SizedBox(width: 9),
          Expanded(child: _actionBtn(Icons.download_outlined, '保存原图',
              widget.onSaveToGallery)),
        ]),
        if (_busy)
          Padding(
            padding: EdgeInsets.only(top: 14),
            child: Center(
                child: CircularProgressIndicator(color: _kBlue)),
          ),
        ],
          ),
        ),
        _bottomBar(),
      ]),
    );
  }

  /// 常驻底栏（beta.18 P1）：复制包含勾选 + 去审查 + 一键生图/复制，
  /// 标签再长也不用滚到底；拨动即记忆。
  Widget _bottomBar() {
    final selected = [_inclArtist, _inclCopyright, _inclMeta, _stripCensor]
        .where((v) => v)
        .length;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: AppColors.cardSolid,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Text('复制包含 · 已选 $selected/4',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _kGray)),
          ]),
          const SizedBox(height: 7),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              _switchChip('包含画师', _inclArtist, (v) {
                setState(() => _inclArtist = v);
                _persistIncl();
              }),
              const SizedBox(width: 7),
              _switchChip('包含版权', _inclCopyright, (v) {
                setState(() => _inclCopyright = v);
                _persistIncl();
              }),
              const SizedBox(width: 7),
              _switchChip('包含元数据', _inclMeta, (v) {
                setState(() => _inclMeta = v);
                _persistIncl();
              }),
              const SizedBox(width: 7),
              _switchChip('去除审查标签', _stripCensor, (v) {
                setState(() => _stripCensor = v);
                _persistIncl();
              }),
            ]),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              flex: 3,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: _kBlue,
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AppRadius.xl))),
                onPressed: () {
                  final (text, removed) = _assembleCounted();
                  if (removed > 0) {
                    _toast('已去除审查/分级标签 $removed 个');
                  }
                  widget.onUsePrompt(text);
                },
                icon: const Icon(Icons.auto_awesome, size: 18),
                label: const Text('一键生图（填入提示词）',
                    style:
                        TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              flex: 2,
              child: _actionBtn(Icons.copy_outlined, '复制提示词', () {
                final (text, removed) = _assembleCounted();
                Clipboard.setData(ClipboardData(text: text));
                final n = text.isEmpty ? 0 : text.split(',').length;
                _toast(removed > 0
                    ? '已复制 $n 个标签，去掉审查/分级 $removed 个'
                    : '已复制 $n 个标签');
              }),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _actionBtn(IconData icon, String label, VoidCallback? onTap,
      {bool active = false}) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: active ? _kBlueDark : _kInk,
        backgroundColor: active ? AppColors.blueTint : Colors.white,
        side: BorderSide(
            color: active ? _kBlue.withOpacity(0.35) : AppColors.line),
        minimumSize: const Size.fromHeight(44),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.lg)),
      ),
      onPressed: onTap,
      icon: Icon(icon, size: 17),
      label: Text(label, style: const TextStyle(fontSize: 13)),
    );
  }

  Widget _infoChip(IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.cardSolid,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: _kGray),
        const SizedBox(width: 4),
        Text(text, style: TextStyle(fontSize: 12, color: _kInk)),
      ]),
    );
  }

  Widget _switchChip(String label, bool value, ValueChanged<bool> onChanged) {
    return Pressable(
      semanticLabel: label,
      onTap: () => onChanged(!value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: value ? _kBlue.withOpacity(0.14) : _kCard,
          borderRadius: BorderRadius.circular(AppRadius.xl),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(value ? Icons.check : Icons.add,
              size: 15, color: value ? _kBlue : _kGray),
          const SizedBox(width: 5),
          Text(label,
              style:
                  TextStyle(fontSize: 13, color: value ? _kBlueDark : _kInk)),
        ]),
      ),
    );
  }

  /// 标签长按：复制 + 释义。标签库有译名显示译名；
  /// 无译名时 ECDICT 替补释义（标注来源，不覆盖标签库译名）。
  Future<void> _tagLongPress(String t) async {
    final cn = _cn[t] ?? '';
    TagItem? ec;
    if (cn.isEmpty) {
      ec = await EcdictManager.instance.lookup(t);
    }
    if (!mounted) return;
    final body = cn.isNotEmpty
        ? cn
        : ec != null
            ? 'ECDICT 替补释义：\n${ec.note}'
            : EcdictManager.instance.downloaded
                ? '标签库与 ECDICT 均无此词释义'
                : '标签库无中文译名；下载 ECDICT 后可替补释义（设置→智能补全）';
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t),
        content: SingleChildScrollView(
          child: Text(body,
              style: const TextStyle(fontSize: 13.5, height: 1.5)),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: t));
              Navigator.pop(context);
              _toast('已复制 $t');
            },
            child: const Text('复制标签'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭')),
        ],
      ),
    );
  }

  Widget _group(String title, List<String> tags, Color color,
      {void Function(String tag)? onTagTap,
      Map<String, String>? cnMap,
      bool collapsible = false}) {
    if (tags.isEmpty) return const SizedBox.shrink();
    final cn = cnMap ?? _cn;
    final collapsed = collapsible && !_metaExpanded;
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: collapsible
              ? () => setState(() => _metaExpanded = !_metaExpanded)
              : null,
          child: Row(children: [
            Container(
              width: 8,
              height: 8,
              decoration:
                  BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 7),
            Text(title,
                style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: _kInk)),
            const SizedBox(width: 6),
            Text('${tags.length}',
                style: TextStyle(fontSize: 12, color: _kGray)),
            if (collapsible) ...[
              const SizedBox(width: 4),
              Icon(collapsed ? Icons.expand_more : Icons.expand_less,
                  size: 16, color: _kGray),
              Text(collapsed ? '展开' : '收起',
                  style: TextStyle(fontSize: 12, color: _kGray)),
            ],
          ]),
        ),
        if (!collapsed) ...[
        const SizedBox(height: 8),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            for (final t in tags)
              GestureDetector(
                onTap: () {
                  if (onTagTap != null) {
                    onTagTap(t);
                  } else {
                    Navigator.pop(context);
                    widget.onSearchTag(t.replaceAll(' ', '_'));
                  }
                },
                onLongPress: () => _tagLongPress(t),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.07),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: color.withOpacity(0.16)),
                  ),
                  child: Text(
                    (cn[t]?.isNotEmpty ?? false) ? '$t · ${cn[t]}' : t,
                    style: TextStyle(
                        fontSize: 12.5,
                        color: _stripCensor && isCensorTag(t)
                            ? _kGray
                            : _kInk,
                        decoration: _stripCensor && isCensorTag(t)
                            ? TextDecoration.lineThrough
                            : null),
                  ),
                ),
              ),
          ],
        ),
        ],
        ],
      ),
    );
  }
}

/// 画师专属作品页：点击画师名进入，查看该画师发布的所有作品。
/// 按当前站机制分离查询（凭据/请求头与图库一致），分级/排序沿用图库
/// 设置且可在此调整；瀑布流分页渲染+分页加载；点作品进详情，一键生图/
/// 测画师带会话快照回主页，返回图库时重开本页原位。
class _ArtistWorksPage extends StatefulWidget {
  final String artist;
  final String source;
  final String ratingMax;
  final String sort;
  final String? danLogin, danKey, gelUserId, gelKey;
  final Map<String, int> testedArtists;
  final bool Function(BooruPost) isFavorite;
  final Future<bool> Function(BooruPost) onToggleFavorite;
  final void Function(String prompt, ExploreSession session) onUsePrompt;
  final void Function(String artist, ExploreSession session)? onTestArtist;
  final Future<void> Function(Uint8List bytes, String name) onSendImg2Img;
  final Future<void> Function(Uint8List bytes, String name) onSendPrecise;
  final Future<void> Function(BooruPost post, String artist) onAddToTray;
  final Future<List<String>> Function(BooruPost post) resolveArtists;
  final Future<Uint8List> Function(String url) download;
  final void Function(String tag) onSearchTag;
  final void Function(String artist) openArtistPage;
  final ExploreSession Function(
      int detailIndex, List<BooruPost> posts, int page, double scroll)
      sessionBuilder;
  final List<BooruPost>? restorePosts;
  final int restorePage;
  final double restoreScroll;
  final int restoreDetailIndex;
  const _ArtistWorksPage({
    required this.artist,
    required this.source,
    required this.ratingMax,
    required this.sort,
    required this.danLogin,
    required this.danKey,
    required this.gelUserId,
    required this.gelKey,
    required this.testedArtists,
    required this.isFavorite,
    required this.onToggleFavorite,
    required this.onUsePrompt,
    required this.onTestArtist,
    required this.onSendImg2Img,
    required this.onSendPrecise,
    required this.onAddToTray,
    required this.resolveArtists,
    required this.download,
    required this.onSearchTag,
    required this.openArtistPage,
    required this.sessionBuilder,
    this.restorePosts,
    this.restorePage = 1,
    this.restoreScroll = 0,
    this.restoreDetailIndex = -1,
  });
  @override
  State<_ArtistWorksPage> createState() => _ArtistWorksPageState();
}

class _ArtistWorksPageState extends State<_ArtistWorksPage> {
  final _api = BooruApi();
  late final ScrollController _scroll;
  final _favTick = ValueNotifier<int>(0);
  late String _ratingMax;
  late String _sort;
  int _page = 1;
  List<BooruPost> _posts = [];
  bool _loading = true;
  bool _loadingMore = false;
  int _fetchGen = 0; // 代次守卫（P1-9），同主图库
  bool _endReached = false;
  bool _offlineCache = false; // 网络失败改看离线缓存
  String? _error;
  int _renderCount = 40;
  int _renderStart = 0;
  Timer? _ratingTimer;

  bool get _dan => widget.source == 'danbooru';
  String get _query => widget.artist.replaceAll(' ', '_');
  int get _tested =>
      widget.testedArtists[
          widget.artist.toLowerCase().replaceAll(RegExp(r'[_\s]+'), '')] ??
      0;

  @override
  void initState() {
    super.initState();
    _ratingMax = widget.ratingMax;
    // 随机排序无法分页看全部作品，画师页落到最新优先；
    // Gel 无收藏数排序，fav 同样回落最新（P1-9）。
    _sort = effectiveExploreSort(
        widget.source, widget.sort == 'random' ? 'new' : widget.sort);
    _scroll = ScrollController(initialScrollOffset: widget.restoreScroll);
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      if (pos.pixels > pos.maxScrollExtent - 1400 &&
          _renderCount < _posts.length) {
        setState(() {
          _renderCount += 40;
          if (_renderCount - _renderStart > 160) _renderStart += 40;
        });
      }
      if (pos.pixels > pos.maxScrollExtent - 600 &&
          !_loadingMore &&
          !_loading &&
          !_endReached) {
        _loadMore();
      }
      if (_renderStart > 0 && pos.pixels < pos.maxScrollExtent * 0.25) {
        setState(() => _renderStart = (_renderStart > 40 ? _renderStart - 40 : 0));
      }
    });
    final restore = widget.restorePosts;
    if (restore != null && restore.isNotEmpty) {
      _posts = List.of(restore);
      _page = widget.restorePage;
      _loading = false;
      _renderCount = restore.length < 120 ? 120 : restore.length;
      _renderStart = (_renderCount > 160 ? _renderCount - 160 : 0);
      if (widget.restoreDetailIndex >= 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _openDetail(_posts[widget.restoreDetailIndex
                .clamp(0, _posts.length - 1)]);
          }
        });
      }
    } else {
      _refresh();
    }
  }

  @override
  void dispose() {
    _ratingTimer?.cancel();
    _favTick.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (mounted) showTopToast(context, msg);
  }

  // 离线缓存键与主图库同规则（不含凭据），双站目录分离
  String _cacheKey(int page) =>
      'artist|$_query|$_ratingMax|$_sort|$page';

  /// 网络优先落盘；失败改读该画师同条件缓存；离线翻页只读缓存。
  Future<List<BooruPost>> _fetch(int page,
      {bool cacheOnly = false}) async {
    final key = _cacheKey(page);
    if (cacheOnly) {
      final cached =
          await BooruOfflineCache.loadPosts(widget.source, key);
      if (cached == null) throw Exception('离线缓存已翻完');
      return cached;
    }
    try {
      final posts = await _api.fetchPosts(
        source: widget.source,
        query: _query,
        page: page,
        ratingMax: _ratingMax,
        sort: _sort,
        login: widget.danLogin,
        apiKey: _dan ? widget.danKey : widget.gelKey,
        userId: widget.gelUserId,
      );
      _offlineCache = false;
      BooruOfflineCache.savePosts(widget.source, key, posts);
      return posts;
    } catch (e) {
      if ('$e'.contains('需要登录')) rethrow;
      final cached =
          await BooruOfflineCache.loadPosts(widget.source, key);
      if (cached == null) rethrow;
      _offlineCache = true;
      AppLog.instance.warn('灵感图库',
          '${widget.source} 画师页网络失败，改看离线缓存 ${cached.length} 张（第 $page 页）');
      return cached;
    }
  }

  Future<void> _refresh() async {
    final gen = ++_fetchGen;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _page = 1;
      _endReached = false;
      _renderCount = 40;
      _renderStart = 0;
    });
    try {
      final posts = await _fetch(1);
      if (!mounted || gen != _fetchGen) return;
      setState(() {
        _posts = posts;
        _loading = false;
        _endReached = !_offlineCache && posts.length < 40;
      });
      AppLog.instance.info('灵感图库',
          '画师页 ${widget.artist} @${widget.source} 首屏 ${posts.length} 张');
    } catch (e) {
      if (mounted && gen == _fetchGen) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _posts.isEmpty) return;
    final gen = _fetchGen;
    setState(() => _loadingMore = true);
    try {
      final more = await _fetch(_page + 1, cacheOnly: _offlineCache);
      if (!mounted || gen != _fetchGen) return;
      setState(() {
        _page++;
        final seen = _posts.map((p) => p.id).toSet();
        _posts.addAll(more.where((p) => !seen.contains(p.id)));
        _loadingMore = false;
        _endReached = more.isEmpty || (!_offlineCache && more.length < 40);
      });
    } catch (_) {
      if (mounted && gen == _fetchGen) {
        setState(() {
          _loadingMore = false;
          _endReached = true;
        });
      }
    }
  }

  ExploreSession _session(int detailIndex) => widget.sessionBuilder(
      detailIndex, _posts, _page, _scroll.hasClients ? _scroll.offset : 0);

  /// 与图库一致：先带会话快照自动跳回主页，下一帧再填入，
  /// 避免主页弹框/提示词页被随后 pop 关掉。
  void _usePrompt(String prompt, int detailIndex) {
    final session = _session(detailIndex);
    Navigator.of(context).popUntil((r) => r.isFirst);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onUsePrompt(prompt, session);
    });
  }

  void _testArtist(String artist, int detailIndex) {
    final cb = widget.onTestArtist;
    if (cb == null) return;
    final session = _session(detailIndex);
    Navigator.of(context).popUntil((r) => r.isFirst);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      cb(artist, session);
    });
  }

  void _openDetail(BooruPost p) {
    final idx = _posts.indexWhere((e) => e.id == p.id);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _BooruDetailPage(
          posts: _posts,
          initialIndex: idx < 0 ? 0 : idx,
          isFavorite: widget.isFavorite,
          onToggleFavorite: (post) async {
            final v = await widget.onToggleFavorite(post);
            _favTick.value++;
            return v;
          },
          onUsePrompt: _usePrompt,
          onSendImg2Img: widget.onSendImg2Img,
          onSendPrecise: widget.onSendPrecise,
          onTestArtist: _testArtist,
          onAddToTray: widget.onAddToTray,
          resolveArtists: widget.resolveArtists,
          onOpenArtist: (a) {
            if (a.toLowerCase() == widget.artist.toLowerCase()) {
              _toast('已在 ${widget.artist} 的作品页');
            } else {
              widget.openArtistPage(a);
            }
          },
          testedArtists: widget.testedArtists,
          download: widget.download,
          onSearchTag: (tag) {
            // 详情已 pop，接着 pop 画师页回图库列表再搜索
            Navigator.of(context).pop();
            widget.onSearchTag(tag);
          },
        ),
      ),
    );
  }

  String _ratingLabel(String r) {
    switch (r.toLowerCase()) {
      case 'g':
      case 'general':
        return '安全';
      case 's':
      case 'sensitive':
        return '敏感';
      case 'q':
      case 'questionable':
        return '擦边';
      case 'e':
      case 'explicit':
        return '露骨';
      default:
        return r;
    }
  }

  Widget _header() {
    final siteColor = _dan ? _kBlue : AppColors.purple;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        color: AppColors.cardSolid,
        borderRadius: BorderRadius.circular(AppRadius.cardXl),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [siteColor, siteColor.withOpacity(0.6)],
              ),
            ),
            child: Text(
                widget.artist.isEmpty
                    ? '?'
                    : widget.artist.substring(0, 1).toUpperCase(),
                style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    color: Colors.white)),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: _kInk)),
                  const SizedBox(height: 3),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    _miniChip(_dan ? 'Danbooru' : 'Gelbooru', siteColor),
                    _miniChip(_tested > 0 ? '已测 ×$_tested' : '未测过',
                        _tested > 0 ? _kGray : _kBlue),
                    if (_posts.isNotEmpty)
                      _miniChip('已加载 ${_posts.length} 张', _kGray),
                  ]),
                ]),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: _tested > 0 ? _kGray : _kBlue,
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.lg))),
              onPressed: widget.onTestArtist == null
                  ? null
                  : () => _testArtist(widget.artist, -1),
              icon: const Icon(Icons.bolt, size: 18),
              label: Text(_tested > 0 ? '已测 ×$_tested · 再测这个画师' : '测这个画师',
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(width: 9),
          IconButton.filledTonal(
            style: IconButton.styleFrom(
              backgroundColor: AppColors.cardSolid,
              foregroundColor: _kInk,
              minimumSize: const Size(44, 44),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  side: BorderSide(color: AppColors.line)),
            ),
            tooltip: '加入画师托盘',
            onPressed: _posts.isEmpty
                ? null
                : () => widget.onAddToTray(_posts.first, widget.artist),
            icon: const Icon(Icons.palette_outlined, size: 19),
          ),
        ]),
      ]),
    );
  }

  Widget _miniChip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(text,
          style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w600, color: color)),
    );
  }

  Widget _controls() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(children: [
        Expanded(
          child: DragSegmented<String>(
            height: 34,
            items: const [
              ('all', '全部'),
              ('g', '安全'),
              ('s', '敏感'),
              ('q', '擦边'),
              ('e', '露骨'),
            ],
            selected: _ratingMax,
            onChanged: (v) {
              if (v == _ratingMax) return;
              setState(() => _ratingMax = v);
              SettingsStore.instance
                  .update((s) => s.setExploreRating(widget.source, v));
              _ratingTimer?.cancel();
              _ratingTimer = Timer(const Duration(milliseconds: 350), () {
                if (mounted) _refresh();
              });
            },
          ),
        ),
        const SizedBox(width: 8),
        PopupMenuButton<String>(
          tooltip: '排序',
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.xl)),
          onSelected: (v) {
            setState(() => _sort = v);
            SettingsStore.instance
                .update((s) => s.setExploreSort(widget.source, v));
            _refresh();
          },
          // Gel 无收藏数排序，不展示假选项（P1-9）。
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'new', child: Text('最新优先')),
            const PopupMenuItem(value: 'score', child: Text('评分优先')),
            if (widget.source != 'gelbooru')
              const PopupMenuItem(value: 'fav', child: Text('收藏数优先')),
          ],
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: AppColors.cardSolid,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: AppColors.line),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.swap_vert, size: 14, color: _kGray),
              const SizedBox(width: 3),
              Text(
                  _sort == 'new'
                      ? '最新'
                      : _sort == 'score'
                          ? '评分'
                          : '收藏数',
                  style: TextStyle(fontSize: 12.5, color: _kInk)),
              Icon(Icons.expand_more, size: 14, color: _kGray),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _body() {
    if (_loading) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator(color: _kBlue),
          SizedBox(height: 12),
          Text('正在加载画师作品…',
              style: TextStyle(fontSize: 12.5, color: _kGray)),
        ]),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.cloud_off_outlined, size: 30, color: _kGray),
            const SizedBox(height: 12),
            Text(_error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: _kGray)),
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: _kBlue,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.pill))),
              onPressed: _refresh,
              child: const Text('重试'),
            ),
          ]),
        ),
      );
    }
    if (_posts.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('这个分级下没有作品\n放宽分级再试试',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: _kGray, height: 1.6)),
        ),
      );
    }
    final colWidth = (MediaQuery.of(context).size.width - 42) / 2;
    final win = masonryWindow(_posts,
        _renderStart > _posts.length ? _posts.length : _renderStart, _renderCount, colWidth, false);
    final cols = win.cols;
    return RefreshIndicator(
      color: _kBlue,
      onRefresh: _refresh,
      child: SingleChildScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 22),
        child: Column(children: [
          if (_offlineCache) _offlineCacheBanner(),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: Column(children: [
              SizedBox(height: win.topHeights[0]),
              _column(cols[0]),
            ])),
            const SizedBox(width: 10),
            Expanded(
                child: Column(children: [
              SizedBox(height: win.topHeights[1]),
              _column(cols[1]),
            ])),
          ]),
          if (_loadingMore)
            Padding(
              padding: EdgeInsets.all(AppSpace.edge),
              child: CircularProgressIndicator(color: _kBlue),
            )
          else if (_endReached && _posts.isNotEmpty)
            Padding(
              padding: EdgeInsets.all(AppSpace.cardPad),
              child: Text('已加载全部作品',
                  style: TextStyle(fontSize: 12, color: _kGray)),
            ),
        ]),
      ),
    );
  }

  Widget _column(List<BooruPost> posts) {
    return Column(children: [
      for (final p in posts)
        Padding(
          key: ValueKey('artist_card_${p.source}_${p.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: _BooruCard(
            post: p,
            ratingLabel: _ratingLabel(p.rating),
            isFavorite: widget.isFavorite,
            favTick: _favTick,
            onTap: () => _openDetail(p),
            onToggleFavorite: () async {
              await widget.onToggleFavorite(p);
              _favTick.value++;
            },
          ),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: _kInk,
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w700)),
          Text(
              '${_dan ? 'Danbooru' : 'Gelbooru'} 画师作品${_tested > 0 ? ' · 已测 ×$_tested' : ''}',
              style: TextStyle(fontSize: 12, color: _kGray)),
        ]),
      ),
      body: Column(children: [
        _header(),
        _controls(),
        Expanded(child: _body()),
      ]),
    );
  }
}

// v0.8.48
