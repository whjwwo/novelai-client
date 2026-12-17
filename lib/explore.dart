import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'booru.dart';
import 'drag_select.dart';
import 'dict.dart';
import 'tags.dart';

import 'theme.dart';

const Color _kBlue = AppColors.blue;
const Color _kBlueDark = AppColors.blueDeep;
const Color _kInk = AppColors.ink;
const Color _kGray = AppColors.ink2;
const Color _kBg = AppColors.bg;
const Color _kCard = AppColors.fillSolid;

class ExplorePage extends StatefulWidget {
  final void Function(String prompt) onUsePrompt;
  final Future<void> Function(Uint8List bytes, String name) onSendImg2Img;
  final Future<void> Function(Uint8List bytes, String name) onSendPrecise;
  const ExplorePage({
    super.key,
    required this.onUsePrompt,
    required this.onSendImg2Img,
    required this.onSendPrecise,
  });
  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage> {
  final _api = BooruApi();
  final _secure = const FlutterSecureStorage();
  final _search = TextEditingController();
  final _scroll = ScrollController();

  String _source = 'danbooru';
  String _ratingMax = 'g';
  String _sort = 'new';
  int _page = 1;
  List<BooruPost> _posts = [];
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;
  bool _favOnly = false;
  List<TagItem> _suggestions = [];

  String? _danLogin, _danKey, _gelUserId, _gelKey;
  List<BooruPost> _favorites = [];
  List<Map<String, dynamic>> _pendingSync = [];

  bool get _loggedIn => _source == 'danbooru'
      ? (_danLogin?.isNotEmpty ?? false) && (_danKey?.isNotEmpty ?? false)
      : (_gelUserId?.isNotEmpty ?? false) && (_gelKey?.isNotEmpty ?? false);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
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
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<File> _favFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/booru_favorites.json');
  }

  Future<void> _init() async {
    _danLogin = await _secure.read(key: 'danbooru_login');
    _danKey = await _secure.read(key: 'danbooru_api_key');
    _gelUserId = await _secure.read(key: 'gelbooru_user_id');
    _gelKey = await _secure.read(key: 'gelbooru_api_key');
    try {
      final f = await _favFile();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        _favorites = ((j['favorites'] as List?) ?? const [])
            .map((e) => BooruPost.fromJson(e as Map<String, dynamic>))
            .toList();
        _pendingSync = ((j['pending'] as List?) ?? const [])
            .map((e) => e as Map<String, dynamic>)
            .toList();
      }
    } catch (_) {}
    if (mounted) setState(() {});
    _refresh();
    _retryPending();
  }

  Future<void> _saveFavorites() async {
    final f = await _favFile();
    await f.writeAsString(jsonEncode({
      'favorites': _favorites.map((e) => e.toJson()).toList(),
      'pending': _pendingSync,
    }));
  }

  bool _isFav(BooruPost p) =>
      _favorites.any((e) => e.source == p.source && e.id == p.id);

  Future<void> _toggleFavorite(BooruPost p) async {
    final nowFav = !_isFav(p);
    setState(() {
      if (nowFav) {
        _favorites.add(p);
      } else {
        _favorites.removeWhere((e) => e.source == p.source && e.id == p.id);
      }
    });
    await _saveFavorites();
    if (!_loggedIn) {
      _toast(nowFav ? '已收藏到本地（设置里登录后可云同步）' : '已取消本地收藏');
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
      _pendingSync.add(
          {'source': p.source, 'id': p.id, 'favorite': nowFav});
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
    await _saveFavorites();
    if (remaining.isEmpty && mounted) _toast('收藏云同步已补齐');
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      duration: const Duration(milliseconds: 1600),
    ));
  }

  Future<List<BooruPost>> _fetch(int page) {
    return _api.fetchPosts(
      source: _source,
      query: _search.text.replaceAll(' ', '_'),
      page: page,
      ratingMax: _ratingMax,
      sort: _sort,
      login: _danLogin,
      apiKey: _source == 'danbooru' ? _danKey : _gelKey,
      userId: _gelUserId,
    );
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
      _page = 1;
    });
    try {
      final posts = await _fetch(1);
      if (mounted) {
        setState(() {
          _posts = posts;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _posts.isEmpty) return;
    setState(() => _loadingMore = true);
    try {
      final more = await _fetch(_page + 1);
      if (mounted) {
        setState(() {
          _page++;
          final seen = _posts.map((p) => p.id).toSet();
          _posts.addAll(more.where((p) => !seen.contains(p.id)));
          _loadingMore = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _onSearchChanged(String value) {
    // 补全：当前段有实际字符才弹，逗号/空格空段不弹
    final seg = value.split(RegExp(r'[, ]')).last.trim();
    if (seg.isEmpty) {
      setState(() => _suggestions = []);
      return;
    }
    setState(() => _suggestions = searchTags(seg, null).take(6).toList());
    DictManager.instance.search(seg, null, limit: 12).then((rows) {
      if (!mounted || rows.isEmpty) return;
      final merged = <String, TagItem>{};
      for (final t in _suggestions) {
        merged[t.en] = t;
      }
      for (final t in rows) {
        merged.putIfAbsent(t.en, () => t);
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
          IconButton(
            tooltip: '我的收藏',
            onPressed: () => setState(() => _favOnly = !_favOnly),
            icon: Icon(_favOnly ? Icons.favorite : Icons.favorite_border,
                color: _favOnly ? _kBlue : _kGray),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: DragSegmented<String>(
            items: const [('danbooru', 'Danbooru'), ('gelbooru', 'Gelbooru')],
            selected: _source,
            onChanged: (v) {
              if (v == _source) return;
              setState(() => _source = v);
              _refresh();
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: TextField(
            controller: _search,
            decoration: InputDecoration(
              hintText: '搜索 tag（中文/拼音/英文补全）',
              prefixIcon: const Icon(Icons.search, color: _kGray),
              suffixIcon: IconButton(
                icon: const Icon(Icons.arrow_forward, color: _kBlue),
                onPressed: () {
                  setState(() => _suggestions = []);
                  _favOnly = false;
                  _refresh();
                },
              ),
              filled: true,
              fillColor: AppColors.fill,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              constraints: const BoxConstraints.tightFor(height: 40),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              isDense: true,
            ),
            onChanged: _onSearchChanged,
            onSubmitted: (_) {
              setState(() => _suggestions = []);
              _favOnly = false;
              _refresh();
            },
          ),
        ),
        if (_suggestions.isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            decoration: BoxDecoration(
              color: const Color(0xE0FFFFFF),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xA6FFFFFF)),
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
            child: Column(children: [
              for (final t in _suggestions)
                InkWell(
                  onTap: () {
                    final parts = _search.text.split(RegExp(r'[, ]'));
                    parts[parts.length - 1] = t.en.replaceAll(' ', '_');
                    _search.text = '${parts.join(' ')} ';
                    _search.selection = TextSelection.collapsed(
                        offset: _search.text.length);
                    setState(() => _suggestions = []);
                  },
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    child: Row(children: [
                      Expanded(
                          child: Text(t.en,
                              style: const TextStyle(
                                  fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: -0.25, color: _kInk))),
                      Text(t.cn,
                          style:
                              const TextStyle(fontSize: 12, color: _kGray)),
                      const SizedBox(width: 8),
                      Text(categoryName(t.category),
                          style:
                              const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: _kGray)),
                    ]),
                  ),
                ),
            ]),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(children: [
            _chip('Safe', _ratingMax == 'g',
                () => setState(() => _ratingMax = 'g')),
            const SizedBox(width: 7),
            _chip('Sensitive', _ratingMax == 's',
                () => setState(() => _ratingMax = 's')),
            const SizedBox(width: 7),
            _chip('Questionable', _ratingMax == 'q',
                () => setState(() => _ratingMax = 'q')),
            const SizedBox(width: 7),
            _chip('Explicit', _ratingMax == 'e',
                () => setState(() => _ratingMax = 'e')),
            const Spacer(),
            DropdownButton<String>(
              value: _sort,
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 'new', child: Text('最新')),
                DropdownMenuItem(value: 'score', child: Text('评分')),
                DropdownMenuItem(value: 'fav', child: Text('收藏数')),
              ],
              onChanged: (v) {
                if (v != null) {
                  setState(() => _sort = v);
                  _refresh();
                }
              },
            ),
          ]),
        ),
        if (_pendingSync.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            child: Row(children: [
              const Icon(Icons.sync_problem, size: 15, color: _kGray),
              const SizedBox(width: 6),
              Text('${_pendingSync.length} 条收藏待同步',
                  style: const TextStyle(fontSize: 12, color: _kGray)),
              TextButton(onPressed: _retryPending, child: const Text('重试')),
            ]),
          ),
        Expanded(child: _body(shown)),
      ]),
    );
  }

  Widget _chip(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: () {
        onTap();
        _favOnly = false;
        _refresh();
      },
      child: Container(
        height: 30,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: active ? _kBlue.withOpacity(0.10) : Colors.white,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
              color: active ? _kBlue.withOpacity(0.30) : AppColors.line),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0D000000),
                blurRadius: 3,
                offset: Offset(0, 1))
          ],
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? _kBlue : _kGray)),
      ),
    );
  }

  Widget _body(List<BooruPost> shown) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _kBlue));
    }
    if (_error != null && !_favOnly) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: _kGray, height: 1.6)),
            const SizedBox(height: 14),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _kBlue),
              onPressed: _refresh,
              child: const Text('重试'),
            ),
          ]),
        ),
      );
    }
    if (shown.isEmpty) {
      return Center(
        child: Text(
          _favOnly ? '还没有收藏\n点图片详情里的爱心收藏' : '没有结果，换个 tag 试试',
          textAlign: TextAlign.center,
          style: const TextStyle(color: _kGray, height: 1.6),
        ),
      );
    }
    // 两列瀑布流（按预估高度分配）
    final cols = <List<BooruPost>>[[], []];
    final heights = [0.0, 0.0];
    for (final p in shown) {
      final i = heights[0] <= heights[1] ? 0 : 1;
      cols[i].add(p);
      heights[i] += p.aspect == 0 ? 1.3 : 1 / p.aspect;
    }
    return RefreshIndicator(
      color: _kBlue,
      onRefresh: _refresh,
      child: SingleChildScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 22),
        child: Column(children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _column(cols[0])),
            const SizedBox(width: 10),
            Expanded(child: _column(cols[1])),
          ]),
          if (_loadingMore)
            const Padding(
              padding: EdgeInsets.all(16),
              child: CircularProgressIndicator(color: _kBlue),
            ),
        ]),
      ),
    );
  }

  Widget _column(List<BooruPost> posts) {
    return Column(children: [
      for (final p in posts)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: GestureDetector(
            onTap: () => _openDetail(p),
            child: Stack(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: AspectRatio(
                  aspectRatio: p.aspect == 0 ? 0.75 : p.aspect,
                  child: Image.network(
                    p.previewUrl,
                    fit: BoxFit.cover,
                    headers: const {'User-Agent': 'NovelAI-Client-Flutter/0.2'},
                    errorBuilder: (_, __, ___) => Container(
                      color: _kCard,
                      child: const Icon(Icons.broken_image_outlined,
                          color: _kGray),
                    ),
                    loadingBuilder: (context, child, progress) =>
                        progress == null
                            ? child
                            : Container(color: _kCard),
                  ),
                ),
              ),
              if (_isFav(p))
                Positioned(
                  top: 6,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.88),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.favorite, size: 14, color: _kBlue),
                  ),
                ),
            ]),
          ),
        ),
    ]);
  }

  void _openDetail(BooruPost p) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _BooruDetailPage(
          post: p,
          isFavorite: _isFav(p),
          onToggleFavorite: () async {
            await _toggleFavorite(p);
            return _isFav(p);
          },
          onUsePrompt: widget.onUsePrompt,
          onSendImg2Img: widget.onSendImg2Img,
          onSendPrecise: widget.onSendPrecise,
          download: _api.downloadImage,
        ),
      ),
    ).then((_) {
      if (mounted) setState(() {});
    });
  }
}

class _BooruDetailPage extends StatefulWidget {
  final BooruPost post;
  final bool isFavorite;
  final Future<bool> Function() onToggleFavorite;
  final void Function(String prompt) onUsePrompt;
  final Future<void> Function(Uint8List bytes, String name) onSendImg2Img;
  final Future<void> Function(Uint8List bytes, String name) onSendPrecise;
  final Future<Uint8List> Function(String url) download;
  const _BooruDetailPage({
    required this.post,
    required this.isFavorite,
    required this.onToggleFavorite,
    required this.onUsePrompt,
    required this.onSendImg2Img,
    required this.onSendPrecise,
    required this.download,
  });
  @override
  State<_BooruDetailPage> createState() => _BooruDetailPageState();
}

class _BooruDetailPageState extends State<_BooruDetailPage> {
  bool _inclArtist = true;
  bool _inclCopyright = false;
  bool _inclMeta = false; // 元数据默认不复制
  late bool _fav = widget.isFavorite;
  Map<String, String> _cn = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final p = widget.post;
    DictManager.instance
        .translate([
          ...p.artistTags,
          ...p.copyrightTags,
          ...p.characterTags,
          ...p.generalTags,
          ...p.metaTags,
        ])
        .then((m) {
      if (mounted) setState(() => _cn = m);
    });
  }

  String _assemble() {
    final p = widget.post;
    final parts = <String>[
      ...p.characterTags,
      ...p.generalTags,
      if (_inclArtist)
        for (final a in p.artistTags) 'artist:$a',
      if (_inclCopyright) ...p.copyrightTags,
      if (_inclMeta) ...p.metaTags,
    ];
    return parts.join(', ');
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(color: _kInk)),
      backgroundColor: Colors.white,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      duration: const Duration(milliseconds: 1600),
    ));
  }

  Future<void> _send(bool precise) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final url = widget.post.sampleUrl.isNotEmpty
          ? widget.post.sampleUrl
          : widget.post.fileUrl;
      final bytes = await widget.download(url);
      final name = '${widget.post.source}_${widget.post.id}.jpg';
      if (precise) {
        await widget.onSendPrecise(bytes, name);
      } else {
        await widget.onSendImg2Img(bytes, name);
      }
      if (mounted) {
        Navigator.pop(context); // 关详情
        Navigator.pop(context); // 关图库回创作页
      }
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.post;
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        foregroundColor: _kInk,
        title: Text('${p.source == 'danbooru' ? 'Danbooru' : 'Gelbooru'} #${p.id}',
            style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            onPressed: () async {
              final v = await widget.onToggleFavorite();
              if (mounted) setState(() => _fav = v);
            },
            icon: Icon(_fav ? Icons.favorite : Icons.favorite_border,
                color: _fav ? _kBlue : _kGray),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Image.network(
              p.sampleUrl.isNotEmpty ? p.sampleUrl : p.previewUrl,
              fit: BoxFit.contain,
              headers: const {'User-Agent': 'NovelAI-Client-Flutter/0.2'},
              errorBuilder: (_, __, ___) => Container(
                height: 240,
                color: _kCard,
                child:
                    const Icon(Icons.broken_image_outlined, color: _kGray),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '${p.width}×${p.height} · 评分 ${p.score} · 收藏 ${p.favCount} · ${p.rating}',
            style: const TextStyle(color: _kGray, fontSize: 12.5),
          ),
          const SizedBox(height: 4),
          GestureDetector(
            onTap: () {
              Clipboard.setData(ClipboardData(text: p.pageUrl));
              _toast('原站链接已复制');
            },
            child: Text(p.pageUrl,
                style: const TextStyle(color: _kBlueDark, fontSize: 12.5)),
          ),
          const SizedBox(height: 16),
          _group('角色', p.characterTags, AppColors.catCharacter),
          _group('版权', p.copyrightTags, AppColors.catCopyright),
          _group('画师', p.artistTags, AppColors.catArtist),
          _group('常规', p.generalTags, _kBlue),
          _group('元数据', p.metaTags, AppColors.catMeta),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            _switchChip('包含画师', _inclArtist,
                (v) => setState(() => _inclArtist = v)),
            _switchChip('包含版权', _inclCopyright,
                (v) => setState(() => _inclCopyright = v)),
            _switchChip('包含元数据', _inclMeta,
                (v) => setState(() => _inclMeta = v)),
          ]),
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: _kBlue,
                minimumSize: const Size.fromHeight(48)),
            onPressed: () {
              widget.onUsePrompt(_assemble());
              Navigator.pop(context);
              Navigator.pop(context);
            },
            child: const Text('一键生图（填入提示词）'),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () {
                  final text = _assemble();
                  Clipboard.setData(ClipboardData(text: text));
                  _toast('已复制 ${text.split(',').length} 个标签');
                },
                child: const Text('复制提示词'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton(
                onPressed: _busy ? null : () => _send(false),
                child: const Text('发送到图生图'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton(
                onPressed: _busy ? null : () => _send(true),
                child: const Text('发送到精确参考'),
              ),
            ),
          ]),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 14),
              child: Center(child: CircularProgressIndicator(color: _kBlue)),
            ),
        ],
      ),
    );
  }

  Widget _switchChip(String label, bool value, ValueChanged<bool> onChanged) {
    return GestureDetector(
      onTap: () => onChanged(!value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: value ? _kBlue.withOpacity(0.14) : _kCard,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(value ? Icons.check_circle : Icons.circle_outlined,
              size: 15, color: value ? _kBlue : _kGray),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(
                  fontSize: 13, color: value ? _kBlueDark : _kInk)),
        ]),
      ),
    );
  }

  Widget _group(String title, List<String> tags, Color color) {
    if (tags.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Text(title,
              style: const TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w600, color: _kInk)),
          const SizedBox(width: 6),
          Text('${tags.length}',
              style: const TextStyle(fontSize: 12, color: _kGray)),
        ]),
        const SizedBox(height: 8),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            for (final t in tags)
              GestureDetector(
                onLongPress: () {
                  Clipboard.setData(ClipboardData(text: t));
                  _toast('已复制 $t');
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: Colors.black.withOpacity(0.06)),
                  ),
                  child: Text(
                    (_cn[t]?.isNotEmpty ?? false) ? '$t · ${_cn[t]}' : t,
                    style: const TextStyle(fontSize: 12.5, color: _kInk),
                  ),
                ),
              ),
          ],
        ),
      ]),
    );
  }
}
