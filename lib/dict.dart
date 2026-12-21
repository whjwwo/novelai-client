import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'app_log.dart';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'pinyin_data.dart';
import 'tags.dart';

/// ffdkj Danbooru 中英对照表完整版管理：
/// 设置里下载 tag.sqlite（约 25MB，每日更新）到应用目录，
/// 补全优先查 SQLite，未下载时用内置精简词库。
class DictManager {
  DictManager._();
  static final DictManager instance = DictManager._();

  static const String kUrl =
      'https://raw.githubusercontent.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table/main/tag.sqlite';

  Database? _db;
  String? _etag;
  DateTime? _downloadedAt;
  int _count = 0;
  bool _ready = false;
  bool _pinyinReady = false;
  bool _pinyinBuilding = false;

  bool get downloaded => _db != null;
  int get count => _count;
  DateTime? get downloadedAt => _downloadedAt;
  String? get etag => _etag;

  Future<File> _dbFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/tag.sqlite');
  }

  Future<File> _metaFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/tag_meta.json');
  }

  /// 启动时调用：已有词库则打开。
  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    try {
      final meta = await _metaFile();
      if (await meta.exists()) {
        final j = jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
        _etag = j['etag'] as String?;
        final ts = (j['downloadedAt'] as num?)?.toInt();
        if (ts != null) {
          _downloadedAt = DateTime.fromMillisecondsSinceEpoch(ts);
        }
      }
      final f = await _dbFile();
      if (await f.exists() && await f.length() > 1024 * 1024) {
        await _open(f.path);
      }
    } catch (_) {
      _db = null;
    }
  }

  Future<void> _open(String path) async {
    await _db?.close();
    _db = await openDatabase(path); // 可写：拼音索引列迁移需要
    final rows = await _db!.rawQuery('SELECT COUNT(*) AS c FROM tags');
    _count = (rows.first['c'] as num?)?.toInt() ?? 0;
    _pinyinReady = false; // 新库需重建/复核拼音索引
    // v0.8.60 性能：同 amenorira，页缓存 + 排序/分类索引后台补齐
    try {
      await _db!.execute('PRAGMA cache_size = -16000');
      await _db!.execute('PRAGMA temp_store = MEMORY');
      await _db!.execute('PRAGMA mmap_size = 268435456');
    } catch (_) {}
    _ensureIndexes(_db!);
  }

  Future<void> _ensureIndexes(Database db) async {
    try {
      await db.execute('CREATE INDEX IF NOT EXISTS idx_name ON tags(name)');
      await db
          .execute('CREATE INDEX IF NOT EXISTS idx_cn_name ON tags(cn_name)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_post_count '
          'ON tags(post_count DESC)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_cat_post '
          'ON tags(category, post_count DESC)');
    } catch (e) {
      AppLog.instance.warn('词典', '索引补齐失败：$e');
    }
  }

  /// 检查更新：HEAD 对比 ETag。返回 true 表示有新版。
  Future<bool> checkUpdate() async {
    final client = HttpClient();
    try {
      final req = await client.headUrl(Uri.parse(kUrl));
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.2');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final remoteEtag = resp.headers.value('etag');
      await resp.drain<void>();
      if (remoteEtag == null) return false;
      return remoteEtag != _etag;
    } finally {
      client.close();
    }
  }

  /// 下载完整词库，onProgress 0-1。
  Future<void> download(void Function(double) onProgress) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(kUrl));
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.2');
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) {
        AppLog.instance.error('词典', '完整词典下载失败 HTTP ${resp.statusCode}');
        throw Exception('下载失败 HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength;
      final target = await _dbFile();
      final tmp = File('${target.path}.tmp');
      final sink = tmp.openWrite();
      var received = 0;
      await for (final chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress(received / total);
      }
      await sink.close();
      await _db?.close();
      _db = null;
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      _etag = resp.headers.value('etag');
      _downloadedAt = DateTime.now();
      await (await _metaFile()).writeAsString(jsonEncode({
        'etag': _etag,
        'downloadedAt': _downloadedAt!.millisecondsSinceEpoch,
      }));
      await _open(target.path);
      onProgress(1);
    } finally {
      client.close();
    }
  }

  /// 用 pinyin-data 给中文译名建全拼/首字母索引列（多音字变体）。
  /// 拼音数据未下载或索引已是当前版本时直接返回；后台构建不卡 UI。
  Future<void> ensurePinyinIndex() async {
    final db = _db;
    final py = PinyinDataManager.instance;
    if (db == null || !py.downloaded || _pinyinBuilding) return;
    _pinyinBuilding = true;
    try {
      final cols = await db.rawQuery('PRAGMA table_info(tags)');
      final names = cols.map((r) => '${r['name']}').toSet();
      await db.execute(
          'CREATE TABLE IF NOT EXISTS _pinyin_meta(k TEXT PRIMARY KEY, v TEXT)');
      final meta = await db.query('_pinyin_meta',
          where: 'k = ?', whereArgs: ['etag']);
      final builtFor = meta.isEmpty ? null : meta.first['v'];
      if (names.contains('py') && builtFor == (py.etag ?? py.version)) {
        _pinyinReady = true;
        return;
      }
      if (!names.contains('py')) {
        await db.execute('ALTER TABLE tags ADD COLUMN py TEXT');
        await db.execute('ALTER TABLE tags ADD COLUMN pyi TEXT');
      }
      final rows =
          await db.rawQuery('SELECT name, cn_name FROM tags');
      final fields = await compute(computePinyinFields, <Object?>[
        rows.map((r) => (r['cn_name'] ?? '') as String).toList(),
        py.readings,
      ]);
      for (var start = 0; start < rows.length; start += 20000) {
        final end =
            start + 20000 > rows.length ? rows.length : start + 20000;
        await db.transaction((txn) async {
          final batch = txn.batch();
          for (var i = start; i < end; i++) {
            batch.update('tags', {'py': fields[i][0], 'pyi': fields[i][1]},
                where: 'name = ?', whereArgs: [rows[i]['name']]);
          }
          await batch.commit(noResult: true);
        });
      }
      await db.execute('CREATE INDEX IF NOT EXISTS idx_py ON tags(py)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_pyi ON tags(pyi)');
      await db.insert(
          '_pinyin_meta', {'k': 'etag', 'v': py.etag ?? py.version},
          conflictAlgorithm: ConflictAlgorithm.replace);
      _pinyinReady = true;
      AppLog.instance.info('拼音', '对照表拼音索引就绪 ${rows.length} 条');
    } catch (e) {
      AppLog.instance.error('拼音', '对照表拼音索引构建失败：$e');
    } finally {
      _pinyinBuilding = false;
    }
  }

  /// LIKE 转义（v0.8.60）：_ % 按字面量，见 amenorira 同名说明。
  static String _esc(String s) =>
      s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  (String, List<Object?>) _where(String q, int? category) {
    final like = _esc(q.replaceAll(' ', '_'));
    final eq = _esc(q);
    const e = " ESCAPE '\\'";
    final where = StringBuffer(
        '(name LIKE ?$e OR name LIKE ?$e OR cn_name LIKE ?$e)');
    final args = <Object?>['$like%', '%_$like%', '%$eq%'];
    final isAscii = q.runes.every((r) => r < 128);
    if (_pinyinReady && isAscii && q.length >= 2) {
      final pq = _esc(q.replaceAll(' ', '').replaceAll('ü', 'v'));
      where.write(
          ' OR py LIKE ?$e OR py LIKE ?$e OR pyi LIKE ?$e OR pyi LIKE ?$e');
      args.addAll(['$pq%', '% $pq%', '$pq%', '% $pq%']);
      final w = '($where)';
      where.clear();
      where.write(w);
    }
    if (category != null) {
      where.write(' AND category = ?');
      args.add(category);
    }
    return (where.toString(), args);
  }

  /// 多变体合并一条 SQL（v0.8.60），同 amenorira._whereMulti。
  (String, List<Object?>) _whereMulti(List<String> queries, int? category) {
    final seen = <String>{};
    final parts = <String>[];
    final args = <Object?>[];
    for (final raw in queries) {
      final q = raw.trim().toLowerCase();
      if (q.isEmpty || !seen.add(q)) continue;
      final (w, a) = _where(q, null);
      parts.add(w);
      args.addAll(a);
    }
    if (parts.isEmpty) return ('0', args);
    var where = parts.length == 1 ? parts.first : '(${parts.join(' OR ')})';
    if (category != null) {
      where = '$where AND category = ?';
      args.add(category);
    }
    return (where, args);
  }

  /// 全量分类计数（补全顶部分类数字用）。
  Future<Map<int, int>> categoryCounts(String query) =>
      categoryCountsMulti([query]);

  Future<Map<int, int>> categoryCountsMulti(List<String> queries) async {
    final db = _db;
    if (db == null || queries.isEmpty) return const {};
    final (where, args) = _whereMulti(queries, null);
    final rows = await db.rawQuery(
        'SELECT category, COUNT(*) AS c FROM tags WHERE $where GROUP BY category',
        args);
    return {
      for (final r in rows)
        ((r['category'] as num?)?.toInt() ?? 0):
            ((r['c'] as num?)?.toInt() ?? 0)
    };
  }

  /// 查完整词库；未下载返回空。name 下划线转空格展示。
  Future<List<TagItem>> search(String query, int? category,
          {int limit = 30}) =>
      searchMulti([query], category, limit: limit);

  Future<List<TagItem>> searchMulti(List<String> queries, int? category,
      {int limit = 30}) async {
    final db = _db;
    if (db == null || queries.isEmpty) return const [];
    final (where, args) = _whereMulti(queries, category);
    final rows = await db.rawQuery(
      'SELECT name, category, cn_name, post_count FROM tags '
      'WHERE $where ORDER BY post_count DESC LIMIT $limit',
      args,
    );
    return rows
        .map((r) => TagItem(
              (r['name'] as String).replaceAll('_', ' '),
              (r['cn_name'] ?? '') as String,
              '',
              (r['category'] as num?)?.toInt() ?? 0,
              (r['post_count'] as num?)?.toInt() ?? 0,
              source: '对照表',
            ))
        .toList();
  }

  /// 批量翻译（灵感图库详情用）：返回 en(空格版) -> 中文。
  Future<Map<String, String>> translate(List<String> tags) async {
    final result = <String, String>{};
    // 先内置精简
    for (final t in kTags) {
      result[t.en] = t.cn;
    }
    final db = _db;
    if (db != null && tags.isNotEmpty) {
      final names = tags.map((t) => t.replaceAll(' ', '_')).toList();
      final placeholders = List.filled(names.length, '?').join(',');
      try {
        final rows = await db.rawQuery(
          'SELECT name, cn_name FROM tags WHERE name IN ($placeholders)',
          names,
        );
        for (final r in rows) {
          result[(r['name'] as String).replaceAll('_', ' ')] =
              (r['cn_name'] ?? '') as String;
        }
      } catch (_) {}
    }
    return result;
  }
}
