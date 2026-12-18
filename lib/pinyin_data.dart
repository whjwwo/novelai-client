import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';

/// mozillazg/pinyin-data 汉字拼音数据管理：
/// 设置里下载 pinyin.txt（约 1MB，4 万+ 汉字，含多音字全部读音），
/// 解析为 char -> 无声调读音表，离线可用；检查更新对比 ETag。
/// 补全的全拼/首字母匹配基于它给标签库中文译名建拼音索引。
class PinyinDataManager {
  PinyinDataManager._();
  static final PinyinDataManager instance = PinyinDataManager._();

  static const String kUrl =
      'https://raw.githubusercontent.com/mozillazg/pinyin-data/master/pinyin.txt';

  /// char -> 'py1,py2'（无声调，ü 记 v）
  Map<String, String> _readings = const {};
  String? _etag;
  String _version = '';
  DateTime? _downloadedAt;
  int _sizeBytes = 0;
  bool _ready = false;

  bool get downloaded => _readings.isNotEmpty;
  int get count => _readings.length;
  int get sizeBytes => _sizeBytes;
  String get version => _version;
  String? get etag => _etag;
  DateTime? get downloadedAt => _downloadedAt;
  Map<String, String> get readings => _readings;

  Future<File> _dataFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/pinyin_data.txt');
  }

  Future<File> _metaFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/pinyin_meta.json');
  }

  /// 启动时调用：已有数据则加载。
  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    try {
      final meta = await _metaFile();
      if (await meta.exists()) {
        final j = jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
        _etag = j['etag'] as String?;
        _version = (j['version'] ?? '') as String;
        _sizeBytes = (j['sizeBytes'] as num?)?.toInt() ?? 0;
        final ts = (j['downloadedAt'] as num?)?.toInt();
        if (ts != null) {
          _downloadedAt = DateTime.fromMillisecondsSinceEpoch(ts);
        }
      }
      final f = await _dataFile();
      if (await f.exists() && await f.length() > 1024 * 50) {
        final text = await f.readAsString();
        _readings = await compute(_parseCompact, text);
      }
    } catch (e) {
      _readings = const {};
      AppLog.instance.error('拼音', '拼音数据加载失败：$e');
    }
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

  /// 下载 pinyin.txt 并解析。onProgress 0-1（下载 0-0.8，解析 0.8-1）。
  /// 失败抛异常，旧数据保留不动。
  Future<void> download(void Function(double) onProgress) async {
    final client = HttpClient();
    String text;
    String? etag;
    var totalBytes = 0;
    try {
      final req = await client.getUrl(Uri.parse(kUrl));
      req.headers.set('User-Agent', 'NovelAI-Client-Flutter/0.8');
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) {
        AppLog.instance.error('拼音', '下载失败 HTTP ${resp.statusCode}');
        throw Exception('下载失败 HTTP ${resp.statusCode}，请检查网络后重试');
      }
      final total = resp.contentLength;
      final bytes = <int>[];
      await for (final chunk in resp) {
        bytes.addAll(chunk);
        if (total > 0) onProgress(bytes.length / total * 0.8);
      }
      totalBytes = bytes.length;
      text = utf8.decode(bytes);
      etag = resp.headers.value('etag');
    } finally {
      client.close();
    }
    onProgress(0.85);
    final parsed = await compute(_parsePinyinTxt, text);
    final readings = parsed.$1;
    if (readings.length < 10000) {
      throw Exception('解析结果异常（${readings.length} 字），已保留旧数据');
    }
    // 存精简版：每行 char\tpy1,py2
    final buf = StringBuffer();
    readings.forEach((ch, pys) => buf.writeln('$ch\t$pys'));
    final target = await _dataFile();
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(buf.toString());
    if (await target.exists()) await target.delete();
    await tmp.rename(target.path);
    _readings = readings;
    _etag = etag;
    _version = parsed.$2;
    _sizeBytes = totalBytes;
    _downloadedAt = DateTime.now();
    await (await _metaFile()).writeAsString(jsonEncode({
      'etag': _etag,
      'version': _version,
      'sizeBytes': _sizeBytes,
      'downloadedAt': _downloadedAt!.millisecondsSinceEpoch,
    }));
    AppLog.instance.info('拼音',
        '拼音数据就绪 $count 字 版本 $_version 下载 ${(totalBytes / 1048576).toStringAsFixed(2)}MB');
    onProgress(1);
  }
}

const Map<String, String> _toneMap = {
  'ā': 'a', 'á': 'a', 'ǎ': 'a', 'à': 'a',
  'ē': 'e', 'é': 'e', 'ě': 'e', 'è': 'e',
  'ī': 'i', 'í': 'i', 'ǐ': 'i', 'ì': 'i',
  'ō': 'o', 'ó': 'o', 'ǒ': 'o', 'ò': 'o',
  'ū': 'u', 'ú': 'u', 'ǔ': 'u', 'ù': 'u',
  'ǖ': 'v', 'ǘ': 'v', 'ǚ': 'v', 'ǜ': 'v', 'ü': 'v',
  'ń': 'n', 'ň': 'n', 'ǹ': 'n', 'ḿ': 'm',
};

String _stripTones(String s) {
  final buf = StringBuffer();
  for (final ch in s.split('')) {
    buf.write(_toneMap[ch] ?? ch);
  }
  return buf.toString();
}

/// 解析 pinyin.txt：U+XXXX: pīn,yīn  # 字
(Map<String, String>, String) _parsePinyinTxt(String text) {
  final out = <String, String>{};
  var version = '';
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.startsWith('#')) {
      if (t.contains('version:')) version = t.split('version:').last.trim();
      continue;
    }
    if (!t.startsWith('U+')) continue;
    final colon = t.indexOf(':');
    final hash = t.indexOf('#');
    if (colon < 0 || hash < 0 || hash <= colon) continue;
    final ch = t.substring(hash + 1).trim();
    if (ch.isEmpty) continue;
    final pys = <String>{};
    for (final p in t.substring(colon + 1, hash).split(',')) {
      final v = _stripTones(p.trim().toLowerCase());
      if (v.isNotEmpty) pys.add(v);
    }
    if (pys.isNotEmpty) out[ch[0]] = pys.join(',');
  }
  return (out, version);
}

Map<String, String> _parseCompact(String text) {
  final out = <String, String>{};
  for (final line in text.split('\n')) {
    final tab = line.indexOf('\t');
    if (tab <= 0) continue;
    out[line.substring(0, tab)] = line.substring(tab + 1).trim();
  }
  return out;
}

/// 隔离线程批量计算拼音字段：入参 [zhList, readings]，
/// 返回每条 [全拼变体(空格分隔), 首字母变体(空格分隔)]。
/// 多音字展开变体（上限 8 组），ü 同时给 v 与 u 两种拼法。
List<List<String>> computePinyinFields(List<Object?> args) {
  final zhList = (args[0] as List).cast<String>();
  final readings = (args[1] as Map).cast<String, String>();
  final out = <List<String>>[];
  for (final zh in zhList) {
    var combos = <List<String>>[<String>[]];
    var has = false;
    for (final ch in zh.split('')) {
      final r = readings[ch];
      if (r == null) continue;
      has = true;
      final pys = r.split(',').take(3).toList();
      final next = <List<String>>[];
      for (final c in combos) {
        for (final p in pys) {
          next.add([...c, p]);
          if (next.length >= 8) break;
        }
        if (next.length >= 8) break;
      }
      combos = next;
    }
    if (!has) {
      out.add(const ['', '']);
      continue;
    }
    final fulls = <String>{};
    final initials = <String>{};
    for (final c in combos) {
      final full = c.join();
      fulls.add(full);
      if (full.contains('v')) fulls.add(full.replaceAll('v', 'u'));
      initials.add(c.map((p) => p[0]).join());
    }
    out.add([fulls.join(' '), initials.join(' ')]);
  }
  return out;
}
