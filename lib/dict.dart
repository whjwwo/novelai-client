import 'dart:convert';
import 'dart:io';
import 'app_log.dart';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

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
    _db = await openDatabase(path, readOnly: true);
    final rows = await _db!.rawQuery('SELECT COUNT(*) AS c FROM tags');
    _count = (rows.first['c'] as num?)?.toInt() ?? 0;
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

  /// 查完整词库；未下载返回空。name 下划线转空格展示。
  Future<List<TagItem>> search(String query, int? category,
      {int limit = 30}) async {
    final db = _db;
    final q = query.trim().toLowerCase();
    if (db == null || q.isEmpty) return const [];
    final like = q.replaceAll(' ', '_');
    final where = StringBuffer(
        "(name LIKE ? OR name LIKE ? OR cn_name LIKE ?)");
    final args = <Object?>['$like%', '%_$like%', '%$q%'];
    if (category != null) {
      where.write(' AND category = ?');
      args.add(category);
    }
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
