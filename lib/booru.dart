import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'app_log.dart';
import 'dart:typed_data';

/// Danbooru / Gelbooru 公开 API 客户端。
/// Danbooru 匿名可浏览；Gelbooru 现需 api_key + user_id（匿名 401），
/// 在灵感图库头像入口登录后带凭据请求。收藏云同步走官方 favorites 接口，
/// 失败由上层排队本地重试。
class BooruPost {
  final String source; // danbooru / gelbooru
  final int id;
  final String previewUrl;
  final String sampleUrl;
  final String fileUrl;
  final int width;
  final int height;
  final String rating; // g/s/q/e 或 general/sensitive/questionable/explicit
  final int score;
  final int favCount;
  final String createdAt; // ISO 时间，空串=未知
  final List<String> artistTags;
  final List<String> copyrightTags;
  final List<String> characterTags;
  final List<String> generalTags;
  final List<String> metaTags;

  const BooruPost({
    required this.source,
    required this.id,
    required this.previewUrl,
    required this.sampleUrl,
    required this.fileUrl,
    required this.width,
    required this.height,
    required this.rating,
    required this.score,
    required this.favCount,
    this.createdAt = '',
    required this.artistTags,
    required this.copyrightTags,
    required this.characterTags,
    required this.generalTags,
    required this.metaTags,
  });

  BooruPost copyWithTags({
    required List<String> artistTags,
    required List<String> copyrightTags,
    required List<String> characterTags,
    required List<String> generalTags,
    required List<String> metaTags,
  }) =>
      BooruPost(
        source: source,
        id: id,
        previewUrl: previewUrl,
        sampleUrl: sampleUrl,
        fileUrl: fileUrl,
        width: width,
        height: height,
        rating: rating,
        score: score,
        favCount: favCount,
        createdAt: createdAt,
        artistTags: artistTags,
        copyrightTags: copyrightTags,
        characterTags: characterTags,
        generalTags: generalTags,
        metaTags: metaTags,
      );

  String get pageUrl => source == 'danbooru'
      ? 'https://danbooru.donmai.us/posts/$id'
      : 'https://gelbooru.com/index.php?page=post&s=view&id=$id';

  double get aspect => height == 0 ? 0.75 : width / height;

  Map<String, dynamic> toJson() => {
        'source': source,
        'id': id,
        'previewUrl': previewUrl,
        'sampleUrl': sampleUrl,
        'fileUrl': fileUrl,
        'width': width,
        'height': height,
        'rating': rating,
        'score': score,
        'favCount': favCount,
        'createdAt': createdAt,
        'artistTags': artistTags,
        'copyrightTags': copyrightTags,
        'characterTags': characterTags,
        'generalTags': generalTags,
        'metaTags': metaTags,
      };

  factory BooruPost.fromJson(Map<String, dynamic> j) => BooruPost(
        source: j['source'] as String,
        id: (j['id'] as num).toInt(),
        previewUrl: (j['previewUrl'] ?? '') as String,
        sampleUrl: (j['sampleUrl'] ?? '') as String,
        fileUrl: (j['fileUrl'] ?? '') as String,
        width: (j['width'] as num?)?.toInt() ?? 0,
        height: (j['height'] as num?)?.toInt() ?? 0,
        rating: (j['rating'] ?? '') as String,
        score: (j['score'] as num?)?.toInt() ?? 0,
        favCount: (j['favCount'] as num?)?.toInt() ?? 0,
        createdAt: (j['createdAt'] ?? '') as String,
        artistTags: _strList(j['artistTags']),
        copyrightTags: _strList(j['copyrightTags']),
        characterTags: _strList(j['characterTags']),
        generalTags: _strList(j['generalTags']),
        metaTags: _strList(j['metaTags']),
      );

  static List<String> _strList(dynamic v) =>
      v is List ? v.map((e) => '$e').toList() : const [];
}

List<String> _splitTags(dynamic v) {
  if (v is! String || v.trim().isEmpty) return const [];
  return v
      .trim()
      .split(RegExp(r'\s+'))
      .map((t) => t.replaceAll('_', ' '))
      .toList();
}

/// 图片 CDN 请求头，双站机制完全分离（2026-12-18 逐项实测）：
/// - Danbooru CDN（cdn.donmai.us）：浏览器式 UA 触发 403（机器人检测），
///   App UA / 无 UA 均 200。只用 App UA，不带 Referer、不伪装浏览器。
/// - Gelbooru 图片站（img*.gelbooru.com）：防盗链，无 Referer 返回 302/空，
///   必须带站点 Referer + 浏览器式 UA 才返回图片。
Map<String, String> booruImageHeaders(String source) => source == 'danbooru'
    ? const {
        'User-Agent': 'NovelAI-Client-Flutter/0.8',
        'Accept': 'image/png,image/jpeg,image/webp,*/*;q=0.8',
      }
    : const {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36 NovelAI-Client/0.8',
        'Referer': 'https://gelbooru.com/',
        'Accept': 'image/avif,image/webp,image/png,image/jpeg,*/*;q=0.8',
      };

/// 规范化图片 URL：协议相对（//host/...）、站内相对路径补全为 https 绝对地址。
String normalizeBooruUrl(dynamic v, String source) {
  var u = (v ?? '').toString().trim();
  if (u.isEmpty) return '';
  if (u.startsWith('//')) return 'https:$u';
  if (u.startsWith('/')) {
    return 'https://${source == 'danbooru' ? 'danbooru.donmai.us' : 'gelbooru.com'}$u';
  }
  if (u.startsWith('http://')) u = 'https://${u.substring(7)}';
  return u;
}

/// 灵感图库离线缓存：已看过的图片与帖子列表（含标签）落盘，
/// 弱网/离线可继续翻。双站机制完全分离：Danbooru / Gelbooru
/// 各自独立缓存目录、独立容量、各自请求头，互不读写。
/// 目录：<cache>/booru_cache/<source>/images|posts/
/// 图片按 URL 哈希命名；每站上限 300MB，超限按修改时间 LRU
/// 清理到 270MB（读缓存时刷新修改时间）。帖子缓存键由上层组装
/// （查询/分级/排序/页码，不含任何凭据）。
class BooruOfflineCache {
  static const int maxBytesPerSource = 300 * 1024 * 1024;
  static const int _targetBytesPerSource = 270 * 1024 * 1024;
  static const int _maxPostFiles = 300;

  static final Map<String, Future<Directory>> _dirs = {};
  static final Map<String, Future<File>> _inFlight = {};
  static final Map<String, DateTime> _lastTouch = {};
  static final Map<String, DateTime> _lastPrune = {};
  static final Set<String> _pruning = {};
  static final Set<String> _pruneChecked = {};

  static void _checkSource(String source) {
    if (source != 'danbooru' && source != 'gelbooru') {
      throw ArgumentError('未知站点: $source');
    }
  }

  /// FNV-1a 双路 32 位哈希（无新依赖），拼 URL 长度防碰撞。
  static String _hash(String s) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193 ^ 0x9e3779b9;
    for (final b in utf8.encode(s)) {
      h1 = ((h1 ^ b) * 0x01000193) & 0xFFFFFFFF;
      h2 = ((h2 ^ (b + 0x9d)) * 0x85ebca6b) & 0xFFFFFFFF;
      h2 ^= h2 >> 13;
      h2 &= 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}-${s.length}';
  }

  static Future<Directory> _dir(String source, String sub) {
    _checkSource(source);
    return _dirs.putIfAbsent('$source/$sub', () async {
      final base = await getApplicationCacheDirectory();
      final d = Directory('${base.path}/booru_cache/$source/$sub');
      await d.create(recursive: true);
      // 每站每会话首次访问时查一次容量，清掉上次遗留的超限部分
      if (_pruneChecked.add(source)) {
        prune(source, force: true);
      }
      return d;
    });
  }

  static String _extOf(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    for (final e in ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.avif']) {
      if (path.endsWith(e)) return e;
    }
    return '.img';
  }

  static Future<File> _imageFile(String source, String url) async {
    final d = await _dir(source, 'images');
    return File('${d.path}/${_hash(url)}${_extOf(url)}');
  }

  /// 命中缓存返回文件（并节流刷新修改时间供 LRU），未命中返回 null。
  static Future<File?> cachedImage(String source, String url) async {
    if (url.isEmpty) return null;
    try {
      final f = await _imageFile(source, url);
      if (!await f.exists() || await f.length() == 0) return null;
      final now = DateTime.now();
      final last = _lastTouch[f.path];
      if (last == null || now.difference(last).inMinutes >= 10) {
        _lastTouch[f.path] = now;
        try {
          await f.setLastModified(now);
        } catch (_) {}
      }
      return f;
    } catch (_) {
      return null;
    }
  }

  /// 优先读缓存文件，未命中按站点请求头下载落盘后返回。
  /// 同一 URL 并发请求合并为一次下载。失败抛异常由上层降级档位。
  static Future<File> imageFile(String source, String url) {
    _checkSource(source);
    final hit = cachedImage(source, url);
    return hit.then((f) {
      if (f != null) return f;
      final key = '$source|$url';
      return _inFlight.putIfAbsent(key, () async {
        try {
          return await _download(source, url);
        } finally {
          _inFlight.remove(key);
        }
      });
    });
  }

  static Future<File> _download(String source, String url) async {
    final target = await _imageFile(source, url);
    // 并发合并之外再查一次，别的路径可能刚写好
    if (await target.exists() && await target.length() > 0) return target;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse(url);
      final req = await client.getUrl(uri);
      booruImageHeaders(source).forEach(req.headers.set);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        await resp.drain<void>().catchError((_) {});
        AppLog.instance
            .error('灵感图库', '图片下载失败 HTTP ${resp.statusCode} ${uri.host}');
        throw Exception('图片下载失败 HTTP ${resp.statusCode}');
      }
      final type = resp.headers.contentType?.mimeType ?? '';
      if (type.startsWith('text/')) {
        // 防盗链/验证页返回 HTML，不是图片，不落盘
        await resp.drain<void>().catchError((_) {});
        throw Exception('图片下载失败：返回了非图片内容');
      }
      final tmp =
          File('${target.path}.tmp-${DateTime.now().microsecondsSinceEpoch}');
      final sink = tmp.openWrite();
      var bytes = 0;
      try {
        await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
          bytes += chunk.length;
          sink.add(chunk);
        }
        await sink.flush();
        await sink.close();
      } catch (e) {
        try {
          await sink.close();
        } catch (_) {}
        try {
          await tmp.delete();
        } catch (_) {}
        rethrow;
      }
      if (bytes == 0) {
        try {
          await tmp.delete();
        } catch (_) {}
        throw Exception('图片下载失败：空响应');
      }
      try {
        await tmp.rename(target.path);
      } catch (_) {
        // 目标已被别的写入占先，用现成的
        try {
          await tmp.delete();
        } catch (_) {}
        if (!await target.exists()) rethrow;
      }
      _lastTouch[target.path] = DateTime.now();
      prune(source);
      return target;
    } finally {
      client.close();
    }
  }

  /// 解码失败等坏缓存：删掉，下次重新下载。
  static Future<void> evictImage(String source, String url) async {
    try {
      final f = await _imageFile(source, url);
      _lastTouch.remove(f.path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  // ---- 帖子列表缓存（含标签分组，离线详情/画师名可用） ----

  static Future<File> _postFile(String source, String key) async {
    final d = await _dir(source, 'posts');
    return File('${d.path}/${_hash(key)}.json');
  }

  /// 保存一页帖子；[latest] 时同时记为该站最近一页，
  /// 离线且无精确命中时供默认浏览兜底。失败静默，不阻塞浏览。
  static Future<void> savePosts(
      String source, String key, List<BooruPost> posts,
      {bool latest = false}) async {
    try {
      final payload = jsonEncode({
        'savedAt': DateTime.now().toIso8601String(),
        'key': key,
        'posts': posts.map((p) => p.toJson()).toList(),
      });
      final f = await _postFile(source, key);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(payload);
      await tmp.rename(f.path);
      if (latest) {
        final d = await _dir(source, 'posts');
        final lf = File('${d.path}/latest.json');
        final ltmp = File('${lf.path}.tmp');
        await ltmp.writeAsString(payload);
        await ltmp.rename(lf.path);
      }
    } catch (_) {}
  }

  static Future<List<BooruPost>?> _readPosts(File f, String source) async {
    try {
      if (!await f.exists()) return null;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map || j['posts'] is! List) return null;
      final posts = (j['posts'] as List)
          .whereType<Map<String, dynamic>>()
          .map(BooruPost.fromJson)
          // 双站分离守卫：只认本目录站点的帖子
          .where((p) => p.source == source)
          .toList();
      try {
        await f.setLastModified(DateTime.now());
      } catch (_) {}
      return posts;
    } catch (_) {
      return null;
    }
  }

  static Future<List<BooruPost>?> loadPosts(String source, String key) async {
    try {
      return await _readPosts(await _postFile(source, key), source);
    } catch (_) {
      return null;
    }
  }

  static Future<List<BooruPost>?> loadLatestPosts(String source) async {
    try {
      final d = await _dir(source, 'posts');
      return await _readPosts(File('${d.path}/latest.json'), source);
    } catch (_) {
      return null;
    }
  }

  /// 容量清理：每站图片+帖子合计超 300MB 时，按修改时间从旧到新
  /// 删图片（帖子 JSON 很小，只在文件数超限时删旧的，latest 保留），
  /// 删到 270MB 为止。节流：同站 60 秒内只查一次（force 除外）。
  static Future<void> prune(String source, {bool force = false}) async {
    _checkSource(source);
    final now = DateTime.now();
    final last = _lastPrune[source];
    if (!force && last != null && now.difference(last).inSeconds < 60) {
      return;
    }
    if (!_pruning.add(source)) return;
    _lastPrune[source] = now;
    try {
      final images = await _dir(source, 'images');
      final postsDir = await _dir(source, 'posts');
      final imgFiles = <(File, int, DateTime)>[];
      var total = 0;
      await for (final e in images.list()) {
        if (e is! File) continue;
        try {
          final st = await e.stat();
          if (e.path.contains('.tmp-')) {
            if (now.difference(st.modified).inHours >= 1) {
              await e.delete().catchError((_) => e);
            }
            continue;
          }
          imgFiles.add((e, st.size, st.modified));
          total += st.size;
        } catch (_) {}
      }
      final postFiles = <(File, int, DateTime)>[];
      await for (final e in postsDir.list()) {
        if (e is! File || e.path.endsWith('.tmp')) continue;
        try {
          final st = await e.stat();
          postFiles.add((e, st.size, st.modified));
          total += st.size;
        } catch (_) {}
      }
      if (postFiles.length > _maxPostFiles) {
        final sorted = postFiles
            .where((e) => !e.$1.path.endsWith('/latest.json'))
            .toList()
          ..sort((a, b) => a.$3.compareTo(b.$3));
        var excess = postFiles.length - _maxPostFiles;
        for (final e in sorted) {
          if (excess <= 0) break;
          try {
            await e.$1.delete();
            total -= e.$2;
            excess--;
          } catch (_) {}
        }
      }
      if (total <= maxBytesPerSource) return;
      imgFiles.sort((a, b) => a.$3.compareTo(b.$3)); // 最旧先删
      var removed = 0;
      var freed = 0;
      for (final e in imgFiles) {
        if (total <= _targetBytesPerSource) break;
        try {
          await e.$1.delete();
          _lastTouch.remove(e.$1.path);
          total -= e.$2;
          freed += e.$2;
          removed++;
        } catch (_) {}
      }
      if (removed > 0) {
        AppLog.instance.info('灵感图库',
            '$source 离线缓存超限清理 $removed 张，释放 ${(freed / 1048576).toStringAsFixed(1)}MB，剩 ${(total / 1048576).toStringAsFixed(1)}MB');
      }
    } catch (_) {
      // 清理失败不影响浏览，下次再查
    } finally {
      _pruning.remove(source);
    }
  }
}

class BooruApi {
  static const String _ua = 'NovelAI-Client-Flutter/0.2';

  Future<dynamic> _getJson(Uri uri) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(uri);
      req.headers.set('User-Agent', _ua);
      req.headers.set('Accept', 'application/json');
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw Exception('需要登录：点灵感图库右上角头像登录');
      }
      if (resp.statusCode != 200) {
        AppLog.instance.error(
            '灵感图库', '请求失败 HTTP ${resp.statusCode} ${uri.host}${uri.path}');
        throw Exception(resp.statusCode >= 500
            ? '站点服务器忙（HTTP ${resp.statusCode}），稍后再试或换个排序'
            : '请求失败 HTTP ${resp.statusCode}');
      }
      return jsonDecode(body);
    } finally {
      client.close();
    }
  }

  /// rating: g(eneral) / s / q / e 上限；sort: new / score / fav / random
  /// 随机：Danbooru random:40 元标签（order:random 全库排序会超时 HTTP 500，
  /// 2026-12-19 实测），Gelbooru sort:random，与搜索标签/分级组合。
  Future<List<BooruPost>> fetchPosts({
    required String source,
    required String query,
    required int page,
    required String ratingMax, // g s q e
    required String sort,
    String? login,
    String? apiKey,
    String? userId,
  }) async {
    if (source == 'danbooru') {
      final tags = <String>[];
      if (query.trim().isNotEmpty) {
        tags.addAll(query.trim().split(RegExp(r'\s+')));
      }
      if (ratingMax != 'all') tags.add('rating:$ratingMax');
      if (sort != 'new') {
        tags.removeWhere((t) => t.startsWith('order:'));
      }
      if (sort == 'score') tags.add('order:score');
      if (sort == 'fav') tags.add('order:favcount');
      if (sort == 'random') {
        tags.removeWhere((t) => t.startsWith('random:'));
        tags.add('random:40');
      }
      final params = <String, String>{
        'limit': '40',
        // random:40 每请求返回新一批，带 page>1 会返回空，随机时不传 page
        if (sort != 'random') 'page': '$page',
        'tags': tags.join(' '),
        if (login != null && login.isNotEmpty) 'login': login,
        if (apiKey != null && apiKey.isNotEmpty) 'api_key': apiKey,
      };
      dynamic data;
      try {
        data = await _getJson(
            Uri.https('danbooru.donmai.us', '/posts.json', params));
      } catch (e) {
        if (sort != 'random') rethrow;
        // 随机降级：随机页码抽取（页码过大 Danbooru 返回 410，控制在 800 内）
        AppLog.instance.warn('灵感图库', 'Danbooru 随机请求失败，降级随机页码');
        final fallbackTags =
            tags.where((t) => !t.startsWith('random:')).toList();
        data = await _getJson(Uri.https('danbooru.donmai.us', '/posts.json', {
          'limit': '40',
          'page': '${1 + DateTime.now().microsecondsSinceEpoch % 800}',
          'tags': fallbackTags.join(' '),
          if (login != null && login.isNotEmpty) 'login': login,
          if (apiKey != null && apiKey.isNotEmpty) 'api_key': apiKey,
        }));
      }
      final list = data as List;
      return list
          .whereType<Map<String, dynamic>>()
          .where((j) => j['preview_file_url'] != null)
          .map((j) => BooruPost(
                source: 'danbooru',
                id: (j['id'] as num).toInt(),
                previewUrl:
                    normalizeBooruUrl(j['preview_file_url'], 'danbooru'),
                sampleUrl: normalizeBooruUrl(
                    j['large_file_url'] ?? j['file_url'], 'danbooru'),
                fileUrl: normalizeBooruUrl(j['file_url'], 'danbooru'),
                width: (j['image_width'] as num?)?.toInt() ?? 0,
                height: (j['image_height'] as num?)?.toInt() ?? 0,
                rating: (j['rating'] ?? 'g') as String,
                score: (j['score'] as num?)?.toInt() ?? 0,
                favCount: (j['fav_count'] as num?)?.toInt() ?? 0,
                createdAt: (j['created_at'] ?? '') as String,
                artistTags: _splitTags(j['tag_string_artist']),
                copyrightTags: _splitTags(j['tag_string_copyright']),
                characterTags: _splitTags(j['tag_string_character']),
                generalTags: _splitTags(j['tag_string_general']),
                metaTags: _splitTags(j['tag_string_meta']),
              ))
          .toList();
    } else {
      final ratingName = {
        'g': 'general',
        's': 'sensitive',
        'q': 'questionable',
        'e': 'explicit',
      }[ratingMax];
      final tags = <String>[];
      if (query.trim().isNotEmpty) {
        tags.addAll(query.trim().split(RegExp(r'\s+')));
      }
      if (ratingName != null) tags.add('rating:$ratingName');
      if (sort == 'score' || sort == 'random') {
        tags.removeWhere((t) => t.startsWith('sort:'));
      }
      if (sort == 'score') tags.add('sort:score');
      if (sort == 'random') tags.add('sort:random');
      final params = <String, String>{
        'page': 'dapi',
        's': 'post',
        'q': 'index',
        'json': '1',
        'limit': '40',
        'pid': '${page - 1}',
        'tags': tags.join(' '),
        if (apiKey != null && apiKey.isNotEmpty) 'api_key': apiKey,
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
      };
      dynamic data;
      try {
        data = await _getJson(Uri.https('gelbooru.com', '/index.php', params));
      } catch (e) {
        if (sort != 'random' || '$e'.contains('需要登录')) rethrow;
        AppLog.instance.warn('灵感图库', 'Gelbooru 随机请求失败，降级随机页码');
        final fallbackTags = tags.where((t) => t != 'sort:random').toList();
        data = await _getJson(Uri.https('gelbooru.com', '/index.php', {
          'page': 'dapi',
          's': 'post',
          'q': 'index',
          'json': '1',
          'limit': '40',
          'pid': '${DateTime.now().microsecondsSinceEpoch % 500}',
          'tags': fallbackTags.join(' '),
          if (apiKey != null && apiKey.isNotEmpty) 'api_key': apiKey,
          if (userId != null && userId.isNotEmpty) 'user_id': userId,
        }));
      }
      final posts = (data is Map ? data['post'] : data) as List? ?? const [];
      final parsed =
          posts.whereType<Map<String, dynamic>>().map(_gelPost).toList();
      return classifyGelbooruPosts(parsed, apiKey: apiKey, userId: userId);
    }
  }

  /// 验证凭据：用凭据拉 1 条帖子，401/403 即凭据无效。
  /// 不记录 Key（日志只记站点与结果）。
  Future<void> verifyCredentials({
    required String source,
    String? login,
    String? apiKey,
    String? userId,
  }) async {
    final Uri uri;
    if (source == 'danbooru') {
      uri = Uri.https('danbooru.donmai.us', '/posts.json', {
        'limit': '1',
        'login': login ?? '',
        'api_key': apiKey ?? '',
      });
    } else {
      uri = Uri.https('gelbooru.com', '/index.php', {
        'page': 'dapi',
        's': 'post',
        'q': 'index',
        'json': '1',
        'limit': '1',
        'api_key': apiKey ?? '',
        'user_id': userId ?? '',
      });
    }
    try {
      await _getJson(uri);
      AppLog.instance.info('灵感图库', '$source 凭据验证通过');
    } catch (e) {
      AppLog.instance.warn('灵感图库', '$source 凭据验证失败');
      rethrow;
    }
  }

  /// 拉取 Danbooru 云端收藏（fav:用户名），用于手动同步合并到本地。
  Future<List<BooruPost>> fetchDanbooruFavorites({
    required String login,
    required String apiKey,
  }) async {
    final data = await _getJson(Uri.https('danbooru.donmai.us', '/posts.json', {
      'limit': '100',
      'tags': 'fav:$login',
      'login': login,
      'api_key': apiKey,
    }));
    final list = data as List;
    return list
        .whereType<Map<String, dynamic>>()
        .where((j) => j['preview_file_url'] != null)
        .map((j) => BooruPost(
              source: 'danbooru',
              id: (j['id'] as num).toInt(),
              previewUrl: normalizeBooruUrl(j['preview_file_url'], 'danbooru'),
              sampleUrl: normalizeBooruUrl(
                  j['large_file_url'] ?? j['file_url'], 'danbooru'),
              fileUrl: normalizeBooruUrl(j['file_url'], 'danbooru'),
              width: (j['image_width'] as num?)?.toInt() ?? 0,
              height: (j['image_height'] as num?)?.toInt() ?? 0,
              rating: (j['rating'] ?? 'g') as String,
              score: (j['score'] as num?)?.toInt() ?? 0,
              favCount: (j['fav_count'] as num?)?.toInt() ?? 0,
              createdAt: (j['created_at'] ?? '') as String,
              artistTags: _splitTags(j['tag_string_artist']),
              copyrightTags: _splitTags(j['tag_string_copyright']),
              characterTags: _splitTags(j['tag_string_character']),
              generalTags: _splitTags(j['tag_string_general']),
              metaTags: _splitTags(j['tag_string_meta']),
            ))
        .toList();
  }

  /// 拉取 Gelbooru 云端收藏：dapi `s=favorite&id=<user_id>` 分页返回
  /// 收藏记录（favorite=帖子 ID），再批量拉帖子详情合并。
  /// 该接口分页有空洞（已删帖），故拉到空页为止，上限 50 页（5000 条）。
  Future<List<BooruPost>> fetchGelbooruFavorites({
    required String userId,
    required String apiKey,
  }) async {
    final ids = <int>[];
    final seen = <int>{};
    for (var pid = 0; pid < 50; pid++) {
      final data = await _getJson(Uri.https('gelbooru.com', '/index.php', {
        'page': 'dapi',
        's': 'favorite',
        'q': 'index',
        'json': '1',
        'id': userId,
        'limit': '100',
        'pid': '$pid',
        'api_key': apiKey,
        'user_id': userId,
      }));
      final list =
          (data is Map ? (data['favorite'] ?? data['post']) : data) as List? ??
              const [];
      if (list.isEmpty) break;
      for (final e in list) {
        final v = e is Map ? (e['favorite'] ?? e['post_id'] ?? e['id']) : e;
        final id = v is num ? v.toInt() : int.tryParse('$v');
        if (id != null && seen.add(id)) ids.add(id);
      }
      if (list.length < 100) break;
    }
    AppLog.instance.info('灵感图库', 'gelbooru 云端收藏记录 ${ids.length} 条');
    if (ids.isEmpty) return const [];
    // 批量拉详情：~id:a ~id:b OR 查询，每批 20；缺漏再逐个补。
    final byId = <int, BooruPost>{};
    for (var i = 0; i < ids.length; i += 20) {
      final chunk = ids.sublist(i, i + 20 > ids.length ? ids.length : i + 20);
      try {
        final data = await _getJson(Uri.https('gelbooru.com', '/index.php', {
          'page': 'dapi',
          's': 'post',
          'q': 'index',
          'json': '1',
          'limit': '100',
          'tags': chunk.map((id) => '~id:$id').join(' '),
          'api_key': apiKey,
          'user_id': userId,
        }));
        final posts = (data is Map ? data['post'] : data) as List? ?? const [];
        for (final j in posts.whereType<Map<String, dynamic>>()) {
          final p = _gelPost(j);
          byId[p.id] = p;
        }
      } catch (_) {
        // 批量失败走逐个补拉
      }
      for (final id in chunk.where((id) => !byId.containsKey(id))) {
        try {
          final data = await _getJson(Uri.https('gelbooru.com', '/index.php', {
            'page': 'dapi',
            's': 'post',
            'q': 'index',
            'json': '1',
            'id': '$id',
            'api_key': apiKey,
            'user_id': userId,
          }));
          final posts =
              (data is Map ? data['post'] : data) as List? ?? const [];
          for (final j in posts.whereType<Map<String, dynamic>>()) {
            final p = _gelPost(j);
            byId[p.id] = p;
          }
        } catch (_) {
          // 已删帖等单条失败跳过
        }
      }
    }
    final raw = ids.where(byId.containsKey).map((id) => byId[id]!).toList();
    final result =
        await classifyGelbooruPosts(raw, apiKey: apiKey, userId: userId);
    AppLog.instance
        .info('灵感图库', 'gelbooru 云端收藏详情拉取 ${result.length}/${ids.length} 张');
    return result;
  }

  /// 下载图片字节（存相册/图生图用）：走离线缓存，
  /// 已缓存直接读盘，未缓存下载落盘后读回，离线也能用看过的图。
  Future<Uint8List> downloadImage(String url) async {
    final source =
        Uri.parse(url).host.contains('donmai') ? 'danbooru' : 'gelbooru';
    final f = await BooruOfflineCache.imageFile(source, url);
    return f.readAsBytes();
  }

  /// 收藏云同步。成功返回 true；失败抛异常由上层排队。
  Future<void> setFavorite({
    required String source,
    required int postId,
    required bool favorite,
    String? login,
    String? apiKey,
    String? userId,
  }) async {
    final client = HttpClient();
    try {
      if (source == 'danbooru') {
        if (login == null ||
            apiKey == null ||
            login.isEmpty ||
            apiKey.isEmpty) {
          throw Exception('Danbooru 未登录');
        }
        final uri = favorite
            ? Uri.https('danbooru.donmai.us', '/favorites.json',
                {'login': login, 'api_key': apiKey})
            : Uri.https('danbooru.donmai.us', '/favorites/$postId.json',
                {'login': login, 'api_key': apiKey});
        final req =
            favorite ? await client.postUrl(uri) : await client.deleteUrl(uri);
        req.headers.set('User-Agent', _ua);
        if (favorite) {
          req.headers.set('Content-Type', 'application/x-www-form-urlencoded');
          req.add(utf8.encode('post_id=$postId'));
        }
        final resp = await req.close().timeout(const Duration(seconds: 30));
        await resp.drain<void>();
        if (resp.statusCode >= 400) {
          AppLog.instance
              .error('灵感图库', 'Danbooru 收藏同步失败 HTTP ${resp.statusCode}');
          throw Exception('Danbooru 收藏同步失败 HTTP ${resp.statusCode}');
        }
      } else {
        if (apiKey == null ||
            userId == null ||
            apiKey.isEmpty ||
            userId.isEmpty) {
          throw Exception('Gelbooru 未登录');
        }
        // Gelbooru 收藏接口需登录态，api_key 方式尽力而为，失败上层排队提示
        final uri = Uri.https('gelbooru.com', '/index.php', {
          'page': 'favorites',
          's': favorite ? 'add' : 'delete',
          'id': '$postId',
          'api_key': apiKey,
          'user_id': userId,
        });
        final req = await client.getUrl(uri);
        req.headers.set('User-Agent', _ua);
        final resp = await req.close().timeout(const Duration(seconds: 30));
        await resp.drain<void>();
        if (resp.statusCode >= 400) {
          AppLog.instance
              .error('灵感图库', 'Gelbooru 收藏同步失败 HTTP ${resp.statusCode}');
          throw Exception('Gelbooru 收藏同步失败 HTTP ${resp.statusCode}');
        }
      }
    } finally {
      client.close();
    }
  }

  /// Gelbooru 标签分类单独适配：dapi 帖子接口不带标签类型，全部标签
  /// 挤在 tags 一串里。用 tag 接口批量查 type（0 常规 / 1 画师 /
  /// 3 版权 / 4 角色 / 5 元数据）后按 Danbooru 同格式拆分，
  /// 详情分组、列表画师名、画师专属页才有数据。
  /// 分类结果内存 + 文件双缓存（gelbooru_tag_types.json），
  /// 查不到的标签记 0 常规避免重复请求；接口失败不阻塞浏览，
  /// 原样返回未分类帖子。
  static final Map<String, int> _gelTagTypes = {};
  static bool _gelTagCacheLoaded = false;
  static Future<void>? _gelTagCacheLoading;

  Future<void> _loadGelTagCache() {
    if (_gelTagCacheLoaded) return Future.value();
    return _gelTagCacheLoading ??= () async {
      try {
        final dir = await getApplicationDocumentsDirectory();
        final f = File('${dir.path}/gelbooru_tag_types.json');
        if (await f.exists()) {
          final j = jsonDecode(await f.readAsString());
          if (j is Map) {
            j.forEach((k, v) {
              if (v is num) _gelTagTypes['$k'] = v.toInt();
            });
          }
        }
      } catch (_) {}
      _gelTagCacheLoaded = true;
    }();
  }

  Future<void> _saveGelTagCache() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final tmp = File('${dir.path}/gelbooru_tag_types.json.tmp');
      await tmp.writeAsString(jsonEncode(_gelTagTypes));
      await tmp.rename('${dir.path}/gelbooru_tag_types.json');
    } catch (_) {}
  }

  Future<List<BooruPost>> classifyGelbooruPosts(List<BooruPost> posts,
      {String? apiKey, String? userId}) async {
    final targets = posts
        .where((p) =>
            p.source == 'gelbooru' &&
            p.artistTags.isEmpty &&
            p.copyrightTags.isEmpty &&
            p.characterTags.isEmpty &&
            p.metaTags.isEmpty &&
            p.generalTags.isNotEmpty)
        .toList();
    if (targets.isEmpty) return posts;
    await _loadGelTagCache();
    String keyOf(String t) => t.trim().replaceAll(' ', '_');
    final unknown = <String>{};
    for (final p in targets) {
      for (final t in p.generalTags) {
        final k = keyOf(t);
        if (k.isNotEmpty && !_gelTagTypes.containsKey(k)) unknown.add(k);
      }
    }
    if (unknown.isNotEmpty) {
      final names = unknown.toList();
      var fetched = 0;
      // 每批 100 个 names，4 批并行；单批失败只跳过该批不缓存
      final chunks = <List<String>>[
        for (var i = 0; i < names.length; i += 100)
          names.sublist(i, i + 100 > names.length ? names.length : i + 100),
      ];
      for (var i = 0; i < chunks.length; i += 4) {
        final batch =
            chunks.sublist(i, i + 4 > chunks.length ? chunks.length : i + 4);
        await Future.wait(batch.map((chunk) async {
          try {
            final uri = Uri.parse(
                'https://gelbooru.com/index.php?page=dapi&s=tag&q=index&json=1'
                '&names=${chunk.map(Uri.encodeComponent).join('+')}'
                '${apiKey != null && apiKey.isNotEmpty ? '&api_key=${Uri.encodeComponent(apiKey)}' : ''}'
                '${userId != null && userId.isNotEmpty ? '&user_id=${Uri.encodeComponent(userId)}' : ''}');
            final data = await _getJson(uri);
            final list =
                (data is Map ? data['tag'] : data) as List? ?? const [];
            final seen = <String>{};
            for (final e in list.whereType<Map<String, dynamic>>()) {
              final name = (e['name'] ?? '').toString();
              final type = e['type'] is num
                  ? (e['type'] as num).toInt()
                  : int.tryParse('${e['type']}') ?? 0;
              if (name.isNotEmpty) {
                _gelTagTypes[name] = type;
                seen.add(name);
              }
            }
            // 接口成功但没返回的标签按常规缓存，不再重复查
            for (final n in chunk) {
              _gelTagTypes.putIfAbsent(n, () => 0);
            }
            fetched += seen.length;
          } catch (e) {
            AppLog.instance.warn('灵感图库', 'Gelbooru 标签分类一批失败：$e');
          }
        }));
      }
      AppLog.instance.info('灵感图库',
          'Gelbooru 标签分类 新查 ${names.length} 个，命中 $fetched，缓存共 ${_gelTagTypes.length}');
      _saveGelTagCache();
    }
    BooruPost split(BooruPost p) {
      if (!targets.contains(p)) return p;
      final artist = <String>[], copy = <String>[], chara = <String>[];
      final general = <String>[], meta = <String>[];
      for (final t in p.generalTags) {
        switch (_gelTagTypes[keyOf(t)] ?? 0) {
          case 1:
            artist.add(t);
            break;
          case 3:
            copy.add(t);
            break;
          case 4:
            chara.add(t);
            break;
          case 5:
            meta.add(t);
            break;
          default:
            general.add(t);
        }
      }
      return p.copyWithTags(
        artistTags: artist,
        copyrightTags: copy,
        characterTags: chara,
        generalTags: general,
        metaTags: meta,
      );
    }

    return posts.map(split).toList();
  }
}

BooruPost _gelPost(Map<String, dynamic> j) => BooruPost(
      source: 'gelbooru',
      id: (j['id'] as num).toInt(),
      previewUrl: _gelPreview(j),
      sampleUrl: normalizeBooruUrl(
          (j['sample_url'] as String?)?.isNotEmpty == true
              ? j['sample_url']
              : j['file_url'],
          'gelbooru'),
      fileUrl: normalizeBooruUrl(j['file_url'], 'gelbooru'),
      width: (j['width'] as num?)?.toInt() ?? 0,
      height: (j['height'] as num?)?.toInt() ?? 0,
      rating: (j['rating'] ?? 'general') as String,
      score: (j['score'] as num?)?.toInt() ?? 0,
      favCount: 0,
      createdAt: _gelCreatedAt(j['created_at']),
      // Gelbooru dapi 不分类型，先全归常规，classifyGelbooruPosts 再拆分
      artistTags: const [],
      copyrightTags: const [],
      characterTags: const [],
      generalTags: _splitTags(j['tags']),
      metaTags: const [],
    );

String _gelCreatedAt(dynamic v) {
  final n = v is num ? v.toInt() : int.tryParse('$v');
  if (n == null || n <= 0) return '';
  return DateTime.fromMillisecondsSinceEpoch(n * 1000, isUtc: true)
      .toIso8601String();
}

/// Gelbooru 预览图：优先 preview_url；缺失时用 directory+image 拼缩略图地址。
String _gelPreview(Map<String, dynamic> j) {
  final u = normalizeBooruUrl(j['preview_url'], 'gelbooru');
  if (u.isNotEmpty) return u;
  final dir = (j['directory'] ?? '').toString();
  final image = (j['image'] ?? '').toString();
  if (dir.isNotEmpty && image.isNotEmpty) {
    final base = image.contains('.')
        ? image.substring(0, image.lastIndexOf('.'))
        : image;
    return 'https://img4.gelbooru.com/thumbnails/$dir/thumbnail_$base.jpg';
  }
  return normalizeBooruUrl(j['sample_url'] ?? j['file_url'], 'gelbooru');
}

// v0.8.15
