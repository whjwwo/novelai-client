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
