import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'app_log.dart';
import 'tags.dart';

/// skywind3000/ECDICT 英汉词典管理（替补词典）：
/// 设置里下载 ecdict.csv（约 66MB）解析入本地 SQLite，离线可用。
/// 只作替补：标签库已有中文译名时不覆盖；无译名时补全/详情长按
/// 显示 ECDICT 释义，中文可反查英文词辅助找 tag。标注来源 ECDICT。
class EcdictManager {
  EcdictManager._();
  static final EcdictManager instance = EcdictManager._();

  static const String kUrl =
      'https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv';

  Database? _db;
  String? _etag;
  DateTime? _downloadedAt;
  int _count = 0;
  int _sizeBytes = 0;
  bool _ready = false;

  bool get downloaded => _db != null;
  int get count => _count;
  int get sizeBytes => _sizeBytes;
  DateTime? get downloadedAt => _downloadedAt;

  Future<File> _dbFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/ecdict.sqlite');
  }

  Future<File> _metaFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/ecdict_meta.json');
  }

  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    try {
      final meta = await _metaFile();
      if (await meta.exists()) {
        final j = jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
        _etag = j['etag'] as String?;
        _sizeBytes = (j['sizeBytes'] as num?)?.toInt() ?? 0;
        final ts = (j['downloadedAt'] as num?)?.toInt();
        if (ts != null) {
          _downloadedAt = DateTime.fromMillisecondsSinceEpoch(ts);
        }
      }
      final f = await _dbFile();
      if (await f.exists() && await f.length() > 1024 * 1024) {
        await _open(f.path);
      }
    } catch (e) {
      _db = null;
      AppLog.instance.error('ECDICT', '词典打开失败：$e');
    }
  }

  Future<void> _open(String path) async {
    await _db?.close();
    _db = await openDatabase(path, readOnly: true);
    final rows = await _db!.rawQuery('SELECT COUNT(*) AS c FROM words');
    _count = (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  Future<bool> checkUpdate() async {
    final client = HttpClient();
    try {
      final req = await client.headUrl(Uri.parse(kUrl));
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.8');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final remote = resp.headers.value('etag');
      await resp.drain<void>();
      if (resp.statusCode != 200) {
        throw Exception('检查失败 HTTP ${resp.statusCode}');
      }
      if (remote == null) return false;
      return remote != _etag;
    } finally {
      client.close();
    }
  }

  /// 下载 ecdict.csv 并解析入库。onProgress 0-1
  /// （下载 0-0.65，解析 0.65-0.85，入库 0.85-1）。失败保留旧词典。
  Future<void> download(void Function(double) onProgress) async {
    final dir = await getApplicationDocumentsDirectory();
    final csvTmp = File('${dir.path}/ecdict.csv.tmp');
    final client = HttpClient();
    String? etag;
    var totalBytes = 0;
    try {
      final req = await client.getUrl(Uri.parse(kUrl));
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.8');
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) {
        AppLog.instance.error('ECDICT', '下载失败 HTTP ${resp.statusCode}');
        throw Exception('下载失败 HTTP ${resp.statusCode}，请检查网络后重试');
      }
      final total = resp.contentLength;
      final sink = csvTmp.openWrite();
      var received = 0;
      await for (final chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress(received / total * 0.65);
      }
      await sink.close();
      totalBytes = received;
      etag = resp.headers.value('etag');
    } finally {
      client.close();
    }

    onProgress(0.68);
    final rows = await compute(_parseEcdictCsvFile, csvTmp.path);
    onProgress(0.85);
    if (rows.length < 50000) {
      throw Exception('解析结果异常（${rows.length} 条），已保留旧词典');
    }

    final target = await _dbFile();
    final tmpPath = '${target.path}.tmp';
    final tmpFile = File(tmpPath);
    if (await tmpFile.exists()) await tmpFile.delete();
    final db = await openDatabase(tmpPath, version: 1,
        onCreate: (db, v) async {
      await db.execute(
          'CREATE TABLE words(word TEXT, phonetic TEXT, translation TEXT)');
      await db.execute('CREATE INDEX idx_word ON words(word)');
    });
    try {
      // 分批事务，避免单事务过大
      for (var start = 0; start < rows.length; start += 20000) {
        final end = start + 20000 > rows.length ? rows.length : start + 20000;
        await db.transaction((txn) async {
          final batch = txn.batch();
          for (var i = start; i < end; i++) {
            batch.insert('words', {
              'word': rows[i][0],
              'phonetic': rows[i][1],
              'translation': rows[i][2],
            });
          }
          await batch.commit(noResult: true);
        });
        onProgress(0.85 + 0.14 * end / rows.length);
      }
    } finally {
      await db.close();
    }
    await _db?.close();
    _db = null;
    if (await target.exists()) await target.delete();
    await tmpFile.rename(target.path);
    if (await csvTmp.exists()) await csvTmp.delete();
    _etag = etag;
    _sizeBytes = totalBytes;
    _downloadedAt = DateTime.now();
    await (await _metaFile()).writeAsString(jsonEncode({
      'etag': _etag,
      'sizeBytes': _sizeBytes,
      'downloadedAt': _downloadedAt!.millisecondsSinceEpoch,
    }));
    await _open(target.path);
    AppLog.instance.info('ECDICT',
        '词典就绪 $_count 条 下载 ${(totalBytes / 1048576).toStringAsFixed(1)}MB');
    onProgress(1);
  }

  TagItem _toItem(Map<String, Object?> r) {
    final translation = (r['translation'] ?? '') as String;
    final phonetic = (r['phonetic'] ?? '') as String;
    return TagItem(
      (r['word'] ?? '') as String,
      translation.split('\n').first,
      '',
      0,
      0,
      source: 'ECDICT',
      note: phonetic.isEmpty ? translation : '/$phonetic/\n$translation',
    );
  }

  /// 补全替补搜索：英文前缀查词；中文按释义反查英文词。
  Future<List<TagItem>> search(String query, {int limit = 5}) async {
    final db = _db;
    final q = query.trim().toLowerCase();
    if (db == null || q.isEmpty) return const [];
    final hasCjk = q.runes.any((r) => r >= 0x4E00 && r <= 0x9FFF);
    try {
      // LIKE 转义（v0.8.60）：_ % 按字面量，前缀可走 idx_word
      final eq = q
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');
      final rows = hasCjk
          ? await db.rawQuery(
              'SELECT word, phonetic, translation FROM words '
              "WHERE translation LIKE ? ESCAPE '\\' ORDER BY LENGTH(word) ASC LIMIT $limit",
              ['%$eq%'])
          : await db.rawQuery(
              'SELECT word, phonetic, translation FROM words '
              "WHERE word LIKE ? ESCAPE '\\' ORDER BY (word = ?) DESC, LENGTH(word) ASC LIMIT $limit",
              ['$eq%', q]);
      return rows.map(_toItem).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 精确查词（标签无译名时替补释义）。多词标签先查整词，再逐词。
  Future<TagItem?> lookup(String word) async {
    final db = _db;
    if (db == null) return null;
    final w = word.trim().toLowerCase().replaceAll('_', ' ');
    if (w.isEmpty) return null;
    final candidates = <String>[w, ...w.split(' ')];
    for (final c in candidates) {
      if (c.length < 2) continue;
      try {
        final rows = await db.rawQuery(
          'SELECT word, phonetic, translation FROM words WHERE word = ? LIMIT 1',
          [c],
        );
        if (rows.isNotEmpty) return _toItem(rows.first);
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}

/// 隔离线程解析 ecdict.csv 文件：word,phonetic,definition,translation,...
/// 只留有中文释义、词形规整的条目，释义去 [网络] 行并截断。
List<List<String>> _parseEcdictCsvFile(String path) {
  final text = File(path).readAsStringSync();
  final rows = _parseCsv(text);
  final out = <List<String>>[];
  final wordRe = RegExp(r"^[A-Za-z][A-Za-z' -]*$");
  for (var i = 1; i < rows.length; i++) {
    final r = rows[i];
    if (r.length < 13) continue;
    final word = r[0].trim().toLowerCase();
    if (word.length < 2 || word.length > 40 || !wordRe.hasMatch(word)) {
      continue;
    }
    // 过滤：单词全留，词组只留常用（有词频/考试标签），约 40 万条
    final common = (r[8].trim().isNotEmpty && r[8].trim() != '0') ||
        (r[9].trim().isNotEmpty && r[9].trim() != '0') ||
        r[7].trim().isNotEmpty ||
        r[5].trim().isNotEmpty ||
        r[6].trim().isNotEmpty;
    if (word.contains(' ') && !common) continue;
    var translation = r[3].replaceAll('\\n', '\n').trim();
    if (translation.isEmpty) continue;
    final lines = translation
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && !s.startsWith('[网络]'))
        .take(3)
        .toList();
    if (lines.isEmpty) continue;
    translation = lines.join('\n');
    if (translation.length > 240) {
      translation = translation.substring(0, 240);
    }
    out.add([word, r[1].trim(), translation]);
  }
  return out;
}

List<List<String>> _parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var i = text.startsWith('\uFEFF') ? 1 : 0;
  final n = text.length;
  while (i < n) {
    final c = text[i];
    if (inQuotes) {
      if (c == '"') {
        if (i + 1 < n && text[i + 1] == '"') {
          field.write('"');
          i += 2;
        } else {
          inQuotes = false;
          i++;
        }
      } else {
        field.write(c);
        i++;
      }
    } else if (c == '"') {
      inQuotes = true;
      i++;
    } else if (c == ',') {
      row.add(field.toString());
      field.clear();
      i++;
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < n && text[i + 1] == '\n') i++;
      row.add(field.toString());
      field.clear();
      if (row.length > 1 || row.first.isNotEmpty) rows.add(row);
      row = <String>[];
      i++;
    } else {
      field.write(c);
      i++;
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}
