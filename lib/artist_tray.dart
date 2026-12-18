import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 画师托盘：逛灵感图库时攒下的待测画师，持久化到本地 JSON。
class ArtistTrayItem {
  final String name; // 画师标签名（空格分隔形式，如 ddcc0123）
  final String source; // danbooru / gelbooru
  final String previewUrl; // 示例图
  final int postId;
  final int addedAt;
  const ArtistTrayItem({
    required this.name,
    required this.source,
    this.previewUrl = '',
    this.postId = 0,
    this.addedAt = 0,
  });
  Map<String, dynamic> toJson() => {
        'name': name,
        'source': source,
        'previewUrl': previewUrl,
        'postId': postId,
        'addedAt': addedAt,
      };
  factory ArtistTrayItem.fromJson(Map<String, dynamic> j) => ArtistTrayItem(
        name: (j['name'] ?? '') as String,
        source: (j['source'] ?? 'danbooru') as String,
        previewUrl: (j['previewUrl'] ?? '') as String,
        postId: (j['postId'] as num?)?.toInt() ?? 0,
        addedAt: (j['addedAt'] as num?)?.toInt() ?? 0,
      );
}

class ArtistTrayStore {
  ArtistTrayStore._();
  static final ArtistTrayStore instance = ArtistTrayStore._();
  final ValueNotifier<List<ArtistTrayItem>> items =
      ValueNotifier<List<ArtistTrayItem>>(const []);
  bool _loaded = false;

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/artist_tray.json');
  }

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString());
        if (data is List) {
          items.value = data
              .whereType<Map<String, dynamic>>()
              .map(ArtistTrayItem.fromJson)
              .where((e) => e.name.isNotEmpty)
              .toList();
        }
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(
          jsonEncode(items.value.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  bool contains(String name) =>
      items.value.any((e) => e.name.toLowerCase() == name.toLowerCase());

  /// 返回 true=新增，false=已在托盘。
  Future<bool> add(ArtistTrayItem item) async {
    await init();
    if (contains(item.name)) return false;
    items.value = [...items.value, item];
    await _save();
    return true;
  }

  Future<void> remove(String name) async {
    items.value =
        items.value.where((e) => e.name != name).toList(growable: false);
    await _save();
  }

  Future<void> clear() async {
    items.value = const [];
    await _save();
  }
}

// v0.8.25 画师托盘存储

/// 已测画师记录：生成成功时写入，删图后仍保留，避免重复测试浪费额度。
/// 与生成历史扫描结果取较大次数合并（见 main）。
class TestedArtistStore {
  TestedArtistStore._();
  static final TestedArtistStore instance = TestedArtistStore._();
  // normalized name -> {name, count, lastAt}
  final ValueNotifier<Map<String, Map<String, dynamic>>> records =
      ValueNotifier<Map<String, Map<String, dynamic>>>(const {});
  bool _loaded = false;

  static String normalize(String name) =>
      name.toLowerCase().replaceAll(RegExp(r'[_\s]+'), '');

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/tested_artists.json');
  }

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString());
        if (data is Map) {
          records.value = {
            for (final e in data.entries)
              if (e.value is Map)
                e.key.toString(): Map<String, dynamic>.from(e.value as Map),
          };
        }
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode(records.value));
    } catch (_) {}
  }

  int countOf(String name) =>
      (records.value[normalize(name)]?['count'] as num?)?.toInt() ?? 0;

  Future<void> record(String name) async {
    if (name.trim().isEmpty) return;
    await init();
    final key = normalize(name);
    final next = Map<String, Map<String, dynamic>>.of(records.value);
    final cur = next[key];
    next[key] = {
      'name': name.trim(),
      'count': ((cur?['count'] as num?)?.toInt() ?? 0) + 1,
      'lastAt': DateTime.now().millisecondsSinceEpoch,
    };
    records.value = next;
    await _save();
  }

  Future<void> clear() async {
    records.value = const {};
    await _save();
  }
}
