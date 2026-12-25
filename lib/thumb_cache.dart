import 'dart:io';
import 'dart:ui' as ui;

import 'package:path_provider/path_provider.dart';

import 'app_log.dart';

/// 画廊缩略图落盘缓存：原图 832×1216 逐张解码是画廊卡顿主因之一，
/// 生成 540px 宽 PNG 缩略图存 documents/thumbs/，列表只读缩略图。
/// 540 对齐 2 列显示物理像素（390pt@3x 列宽约 174pt≈522px），
/// 旧 360 在 2 列下必然发糊，cacheWidth 再对齐也补不回源图细节。
/// 路径由原图路径+修改时间哈希决定，同步可算，卡片无闪烁；
/// 缺失时后台生成，下次进入画廊生效。总量超限按修改时间清理最旧。
class ThumbCache {
  ThumbCache._();
  static final ThumbCache instance = ThumbCache._();

  static const int thumbWidth = 540;
  static const int maxBytes = 200 << 20; // 200MB 上限
  Directory? _dir;
  final Set<String> _pending = {};

  Future<Directory> _ensureDir() async {
    if (_dir != null) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory('${docs.path}/thumbs');
    await d.create(recursive: true);
    _dir = d;
    return d;
  }

  String _key(String path, int mtimeMs) {
    // FNV-1a 哈希，避免引入依赖；路径+mtime 变化即新缩略图
    var h = 0x811c9dc5;
    // 宽度进 key：提宽后旧 360 缩略图自动失效重生，不会一直命中糊图；
    // 旧文件成孤儿，由 200MB 上限清理按最旧回收。
    final s = '$path@$mtimeMs@w$thumbWidth';
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  /// 同步返回可用的缩略图路径（已生成），否则返回 null 并后台生成。
  String? thumbPathSync(String originalPath) {
    final dir = _dir;
    if (dir == null) {
      _ensureDir().then((_) => _generate(originalPath));
      return null;
    }
    final f = File(originalPath);
    int mtime = 0;
    try {
      mtime = f.lastModifiedSync().millisecondsSinceEpoch;
    } catch (_) {
      return null;
    }
    final thumb = File('${dir.path}/${_key(originalPath, mtime)}.png');
    if (thumb.existsSync() && thumb.lengthSync() > 0) return thumb.path;
    _generate(originalPath, thumbPath: thumb.path);
    return null;
  }

  Future<void> _generate(String originalPath, {String? thumbPath}) async {
    if (!_pending.add(originalPath)) return;
    try {
      final dir = await _ensureDir();
      final f = File(originalPath);
      if (!await f.exists()) return;
      final mtime = (await f.lastModified()).millisecondsSinceEpoch;
      final out =
          File(thumbPath ?? '${dir.path}/${_key(originalPath, mtime)}.png');
      if (await out.exists() && await out.length() > 0) return;
      final bytes = await f.readAsBytes();
      final codec =
          await ui.instantiateImageCodec(bytes, targetWidth: thumbWidth);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      if (data == null) return;
      // 原子写：先临时文件再改名，避免半截文件被当缓存读
      final tmp = File('${out.path}.tmp');
      await tmp.writeAsBytes(data.buffer.asUint8List(), flush: true);
      await tmp.rename(out.path);
      _maybeCleanup(dir);
    } catch (e) {
      AppLog.instance.warn('缩略图', '生成失败 $originalPath: $e');
    } finally {
      _pending.remove(originalPath);
    }
  }

  Future<void> _maybeCleanup(Directory dir) async {
    try {
      final files = await dir
          .list()
          .where((e) => e is File && e.path.endsWith('.png'))
          .cast<File>()
          .toList();
      var total = 0;
      final stats = <(File, int, DateTime)>[];
      for (final f in files) {
        final st = await f.stat();
        total += st.size;
        stats.add((f, st.size, st.modified));
      }
      if (total <= maxBytes) return;
      stats.sort((a, b) => a.$3.compareTo(b.$3));
      for (final (f, size, _) in stats) {
        if (total <= maxBytes) break;
        await f.delete();
        total -= size;
      }
    } catch (_) {}
  }

  /// 启动时预热目录，后续 thumbPathSync 才能同步命中。
  Future<void> init() => _ensureDir();
}
