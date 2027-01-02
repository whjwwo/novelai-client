import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';

/// 缩略图等待队列（纯逻辑，可单测）。
///
/// 审计 P1-1：旧队列无界，快速滑过 4931 张会欠债数千张后台解码；
/// 已排队项再次可见不提优先级，往回滑时当前屏沉在队底。
/// 现在：等待上限 [cap]，超限丢最旧未开始任务（之后再滑到可重新入队）；
/// 再次请求已排队项移到队尾——出队走 LIFO（后请求先做），队尾即最高优先级。
class ThumbQueue {
  ThumbQueue({this.cap = 120});

  final int cap;
  final List<String> _items = [];

  int get length => _items.length;
  bool contains(String path) => _items.contains(path);

  /// 入队。已在队中则提优先级并返回 null；超限丢最旧并返回被丢路径，
  /// 调用方据此清掉「已排队」标记，之后可重新入队。
  String? enqueue(String path) {
    if (_items.remove(path)) {
      _items.add(path);
      return null;
    }
    _items.add(path);
    if (_items.length > cap) return _items.removeAt(0);
    return null;
  }

  /// 已排队项再次被请求（重新进入窗口）：移到队尾提优先级。
  void touch(String path) {
    if (_items.remove(path)) _items.add(path);
  }

  /// 后请求先做：快速滚动时当前屏优先于已滑过的。
  String? popNext() => _items.isEmpty ? null : _items.removeLast();

  void remove(String path) => _items.remove(path);

  /// 队序快照（队首最旧、队尾最高优先级），仅测试用。
  @visibleForTesting
  List<String> get debugOrder => List.unmodifiable(_items);
}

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
///
/// 审计 Phase3（附录2 P1-1/P1-7）再补：
/// - 等待队列上限 120，超限丢最旧；已排队项再次可见重排队提优先级；
/// - 离开画廊/生成中由主页调 [setThrottled] 降并发到 1，不与生成抢 CPU；
/// - 清理加互斥、只删超过 10 分钟的 .tmp（不删在飞生成的 tmp，
///   旧实现会把正在写的 tmp 删掉导致 rename 失败、该图永久失败）；
/// - 维护累计字节估算，未超限时周期清理直接跳过，不再每 100 张全目录 stat。
class ThumbCache {
  ThumbCache._();
  static final ThumbCache instance = ThumbCache._();

  static const int thumbWidth = 540;
  static const int maxBytes = 512 << 20; // JPEG 后 512MB 可覆盖约五千张
  static const int queueCap = 120;
  static const Duration tmpMaxAge = Duration(minutes: 10);
  static const _channel = MethodChannel('novelai_client/thumb');

  Directory? _dir;
  Future<Directory>? _dirFuture;

  /// 已确认存在的缩略图：原图路径 → 缩略图路径。build 命中零 IO。
  final Map<String, String> _resolved = {};

  /// 已排队/生成中/失败过的原图，避免 build 反复 stat 与重复排队。
  final Set<String> _queued = {};
  final Set<String> _failed = {};
  final ThumbQueue _queue = ThumbQueue(cap: queueCap);
  int _running = 0;
  int _maxConcurrent = 2;
  int _generatedSinceCleanup = 0;

  /// 累计字节估算：启动清理全扫时校准，之后每生成一张累加；
  /// null 表示未知（尚未校准），周期清理据此决定要不要全扫。
  int? _approxBytes;
  bool _cleaning = false;

  /// 等缩略图就绪的等待者（氛围色读缩略图用）。
  final Map<String, List<Completer<String?>>> _waiters = {};

  /// 新缩略图就绪通知：画廊监听后只在该图当前可见时局部刷新，
  /// 把卡片从原图大解码换成缩略图。
  final ValueNotifier<int> readyNotifier = ValueNotifier(0);
  String? lastReadyOriginal;

  /// 离开画廊/生成中降并发到 1（不暂停：新图缩略图仍缓慢补齐），
  /// 回到画廊且不在生成时恢复 2。主页 build 时按状态同步调用，幂等。
  void setThrottled(bool throttled) {
    final next = throttled ? 1 : 2;
    if (_maxConcurrent == next) return;
    _maxConcurrent = next;
    if (!throttled) _pump();
  }

  @visibleForTesting
  int get debugMaxConcurrent => _maxConcurrent;
  @visibleForTesting
  int get debugQueueLength => _queue.length;

  Future<Directory> _ensureDir() {
    if (_dir != null) return Future.value(_dir);
    return _dirFuture ??= () async {
      final docs = await getApplicationDocumentsDirectory();
      final d = Directory('${docs.path}/thumbs');
      await d.create(recursive: true);
      _dir = d;
      // 启动清理一次：回收旧 PNG、超龄 tmp 与超限最旧 JPEG，并校准字节估算
      _maybeCleanup(d, force: true);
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

  /// 只查已就绪缩略图，不入队（氛围色等只读场景）。
  String? peek(String originalPath) => _resolved[originalPath];

  /// 同步返回可用的缩略图路径（已生成），否则返回 null 并排队生成。
  /// 命中内存表时零文件 IO；未命中每个原图一生只同步 stat 一次。
  /// 已在等待队列中的图再次被请求（重新滑进窗口）时重排队提优先级。
  String? thumbPathSync(String originalPath) {
    final hit = _resolved[originalPath];
    if (hit != null) return hit;
    if (_queued.contains(originalPath)) {
      _queue.touch(originalPath);
      return null;
    }
    if (_failed.contains(originalPath)) return null;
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

  /// 等缩略图就绪（氛围色提取读缩略图而非整张原图）。
  /// 超时/失败/被队列淘汰返回 null，调用方回退原图。
  Future<String?> ensureThumb(String originalPath,
      {Duration timeout = const Duration(milliseconds: 1200)}) async {
    final hit = thumbPathSync(originalPath);
    if (hit != null) return hit;
    if (_failed.contains(originalPath)) return null;
    final completer = Completer<String?>();
    _waiters.putIfAbsent(originalPath, () => []).add(completer);
    try {
      return await completer.future.timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  void _completeWaiters(String originalPath, String? thumbPath) {
    final waiters = _waiters.remove(originalPath);
    if (waiters == null) return;
    for (final w in waiters) {
      if (!w.isCompleted) w.complete(thumbPath);
    }
  }

  void _enqueue(String originalPath) {
    _queued.add(originalPath);
    final dropped = _queue.enqueue(originalPath);
    if (dropped != null && dropped != originalPath) {
      // 被淘汰的最旧任务清标记，之后再滑到可重新入队；等待者回退原图
      _queued.remove(dropped);
      _completeWaiters(dropped, null);
    }
    _pump();
  }

  void _pump() {
    while (_running < _maxConcurrent) {
      final path = _queue.popNext();
      if (path == null) return;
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
        _completeWaiters(originalPath, null);
        return;
      }
      final mtime = (await f.lastModified()).millisecondsSinceEpoch;
      final out = File('${dir.path}/${_key(originalPath, mtime)}.jpg');
      if (await out.exists() && await out.length() > 0) {
        _resolved[originalPath] = out.path;
        _completeWaiters(originalPath, out.path);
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
        _completeWaiters(originalPath, null);
        return;
      }
      _resolved[originalPath] = out.path;
      lastReadyOriginal = originalPath;
      readyNotifier.value++;
      _completeWaiters(originalPath, out.path);
      if (_approxBytes != null) {
        try {
          _approxBytes = _approxBytes! + await out.length();
        } catch (_) {}
      }
      if (++_generatedSinceCleanup >= 100) {
        _generatedSinceCleanup = 0;
        _maybeCleanup(dir);
      }
    } catch (e) {
      _failed.add(originalPath);
      _completeWaiters(originalPath, null);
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

  /// tmp 是否可删：只删超过 [tmpMaxAge] 的，在飞生成的 tmp 不碰。
  static bool shouldDeleteTmp(DateTime modified, DateTime now) =>
      now.difference(modified) > tmpMaxAge;

  /// 清理：互斥防并发；周期清理在字节估算未超限时直接跳过（免全扫），
  /// 只有启动（[force]）或估算超限/未知时才全目录扫描。
  Future<void> _maybeCleanup(Directory dir, {bool force = false}) async {
    if (_cleaning) return;
    if (!force && _approxBytes != null && _approxBytes! <= maxBytes) return;
    _cleaning = true;
    try {
      final now = DateTime.now();
      final files =
          await dir.list().where((e) => e is File).cast<File>().toList();
      var total = 0;
      final stats = <(File, int, DateTime)>[];
      for (final f in files) {
        if (f.path.endsWith('.tmp')) {
          // 只回收超龄残留；在飞生成的 tmp 删掉会让 rename 失败、
          // 该图进 _failed 永久不再重试（审计 P1-7）
          try {
            final st = await f.stat();
            if (shouldDeleteTmp(st.modified, now)) await f.delete();
          } catch (_) {}
          continue;
        }
        // 旧版 PNG 缩略图直接回收
        if (f.path.endsWith('.png')) {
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
      _approxBytes = total;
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
      _approxBytes = total;
    } catch (_) {
    } finally {
      _cleaning = false;
    }
  }

  /// 启动时预热目录，后续 thumbPathSync 才能同步命中。
  Future<void> init() => _ensureDir();
}
