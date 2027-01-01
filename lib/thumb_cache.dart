import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';

/// 画廊缩略图落盘缓存。
///
/// v0.10.1-beta.3 性能修复（画廊 4931 张下滑卡/加载不出）：
/// 旧实现三处叠加成灾——
/// 1) 缩略图是 540px PNG，单张数百 KB，4931 张远超 200MB 上限，
///    清理删最旧→下次进画廊又重生→永远在解码原图+编码 PNG；
/// 2) 每生成一张就全目录 list+stat 做清理，O(n²)；
/// 3) thumbPathSync 在 build 里每卡两次同步 stat/exists/length，
///    且缺失时无并发上限地同时生成几百张。
/// 新实现：原生通道生成 JPEG（单张约 50–90KB，上限提到 512MB
/// 足够覆盖五千张）、内存命中表避免重复同步 IO、生成队列限并发 2
/// 且后请求先做（滚动时先补当前屏）、清理只在启动与每 100 张时跑，
/// 旧 PNG 缩略图在清理时回收。
class ThumbCache {
  ThumbCache._();
  static final ThumbCache instance = ThumbCache._();

  static const int thumbWidth = 540;
  static const int maxBytes = 512 << 20; // JPEG 后 512MB 可覆盖约五千张
  static const int _maxConcurrent = 2;
  static const _channel = MethodChannel('novelai_client/thumb');

  Directory? _dir;
  Future<Directory>? _dirFuture;

  /// 已确认存在的缩略图：原图路径 → 缩略图路径。build 命中零 IO。
  final Map<String, String> _resolved = {};

  /// 已排队/生成中/失败过的原图，避免 build 反复 stat 与重复排队。
  final Set<String> _queued = {};
  final Set<String> _failed = {};
  final List<String> _queue = [];
  int _running = 0;
  int _generatedSinceCleanup = 0;

  /// 新缩略图就绪通知：画廊监听后只在该图当前可见时局部刷新，
  /// 把卡片从原图大解码换成缩略图。
  final ValueNotifier<int> readyNotifier = ValueNotifier(0);
  String? lastReadyOriginal;

  Future<Directory> _ensureDir() {
    if (_dir != null) return Future.value(_dir);
    return _dirFuture ??= () async {
      final docs = await getApplicationDocumentsDirectory();
      final d = Directory('${docs.path}/thumbs');
      await d.create(recursive: true);
      _dir = d;
      // 启动清理一次：回收旧 PNG 与超限最旧 JPEG
      _maybeCleanup(d);
      return d;
    }();
  }

  String _key(String path, int mtimeMs) {
    // FNV-1a 哈希，避免引入依赖；路径+mtime+宽度+格式变化即新缩略图
    var h = 0x811c9dc5;
    final s = '$path@$mtimeMs@w$thumbWidth@jpg';
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  /// 同步返回可用的缩略图路径（已生成），否则返回 null 并排队生成。
  /// 命中内存表时零文件 IO；未命中每个原图一生只同步 stat 一次。
  String? thumbPathSync(String originalPath) {
    final hit = _resolved[originalPath];
    if (hit != null) return hit;
    if (_queued.contains(originalPath) || _failed.contains(originalPath)) {
      return null;
    }
    final dir = _dir;
    if (dir == null) {
      _enqueue(originalPath);
      _ensureDir().then((_) => _pump());
      return null;
    }
    int mtime;
    try {
      mtime = File(originalPath).lastModifiedSync().millisecondsSinceEpoch;
    } catch (_) {
      _failed.add(originalPath);
      return null;
    }
    final thumb = File('${dir.path}/${_key(originalPath, mtime)}.jpg');
    try {
      if (thumb.existsSync() && thumb.lengthSync() > 0) {
        _resolved[originalPath] = thumb.path;
        return thumb.path;
      }
    } catch (_) {}
    _enqueue(originalPath);
    return null;
  }

  /// 主动预生成（如刚生成完一张）：不阻塞，排队后台做。
  void request(String originalPath) {
    if (_resolved.containsKey(originalPath)) return;
    thumbPathSync(originalPath);
  }

  void _enqueue(String originalPath) {
    if (!_queued.add(originalPath)) return;
    _queue.add(originalPath);
    _pump();
  }

  void _pump() {
    while (_running < _maxConcurrent && _queue.isNotEmpty) {
      // 后请求先做：快速滚动时当前屏的图优先于已滑过的
      final path = _queue.removeLast();
      _running++;
      _generate(path).whenComplete(() {
        _running--;
        _queued.remove(path);
        _pump();
      });
    }
  }

  Future<void> _generate(String originalPath) async {
    try {
      final dir = await _ensureDir();
      final f = File(originalPath);
      if (!await f.exists()) {
        _failed.add(originalPath);
        return;
      }
      final mtime = (await f.lastModified()).millisecondsSinceEpoch;
      final out = File('${dir.path}/${_key(originalPath, mtime)}.jpg');
      if (await out.exists() && await out.length() > 0) {
        _resolved[originalPath] = out.path;
        return;
      }
      var ok = false;
      try {
        ok = await _channel.invokeMethod<bool>('makeThumb', {
              'src': originalPath,
              'dst': out.path,
              'width': thumbWidth,
              'quality': 80,
            }) ??
            false;
      } catch (_) {
        ok = false; // 通道不可用（旧包/测试环境）走 Dart 兜底
      }
      if (!ok) ok = await _generateDart(f, out);
      if (!ok) {
        _failed.add(originalPath);
        return;
      }
      _resolved[originalPath] = out.path;
      lastReadyOriginal = originalPath;
      readyNotifier.value++;
      if (++_generatedSinceCleanup >= 100) {
        _generatedSinceCleanup = 0;
        _maybeCleanup(dir);
      }
    } catch (e) {
      _failed.add(originalPath);
      AppLog.instance.warn('缩略图', '生成失败 $originalPath: $e');
    }
  }

  /// Dart 兜底：PNG 字节写进 .jpg 名（Flutter 按内容解码），
  /// 只在原生通道不可用时用，体积大但功能不断。
  Future<bool> _generateDart(File f, File out) async {
    final bytes = await f.readAsBytes();
    final codec =
        await ui.instantiateImageCodec(bytes, targetWidth: thumbWidth);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    codec.dispose();
    if (data == null) return false;
    final tmp = File('${out.path}.tmp');
    await tmp.writeAsBytes(data.buffer.asUint8List(), flush: true);
    await tmp.rename(out.path);
    return true;
  }

  Future<void> _maybeCleanup(Directory dir) async {
    try {
      final files = await dir.list().where((e) => e is File).cast<File>().toList();
      var total = 0;
      final stats = <(File, int, DateTime)>[];
      for (final f in files) {
        // 旧版 PNG 缩略图与残留 tmp 直接回收
        if (f.path.endsWith('.png') || f.path.endsWith('.tmp')) {
          try {
            await f.delete();
          } catch (_) {}
          continue;
        }
        if (!f.path.endsWith('.jpg')) continue;
        final st = await f.stat();
        total += st.size;
        stats.add((f, st.size, st.modified));
      }
      if (total <= maxBytes) return;
      stats.sort((a, b) => a.$3.compareTo(b.$3));
      for (final (f, size, _) in stats) {
        if (total <= maxBytes) break;
        try {
          await f.delete();
          total -= size;
          _resolved.removeWhere((_, v) => v == f.path);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 启动时预热目录，后续 thumbPathSync 才能同步命中。
  Future<void> init() => _ensureDir();
}
