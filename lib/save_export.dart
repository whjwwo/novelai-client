import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

import 'app_log.dart';

/// 保存到系统相册 / 导出到用户选择的位置（SAF 文件管理器）。
/// 原生实现见 MainActivity 的 novelai_client/files 通道：
/// - saveToGallery：MediaStore 写入 Pictures/NovelAI，Android 10+ 免权限，
///   更低版本运行时申请 WRITE_EXTERNAL_STORAGE。
/// - exportFile：ACTION_CREATE_DOCUMENT，用户在系统文件管理器选目录与文件名。
class SaveExport {
  static const MethodChannel _channel = MethodChannel('novelai_client/files');

  static String _mimeOf(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.zip')) return 'application/zip';
    return 'image/png';
  }

  static String _nameOf(String path) => path.split('/').last;

  static String _withFormat(String name, String? format) {
    if (format == null) return name;
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    return '$base.$format';
  }

  static String _mimeFor(String? format, String path) {
    switch (format) {
      case 'jpg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      case 'png':
        return 'image/png';
      default:
        return _mimeOf(path);
    }
  }

  /// 系统浏览器打开链接（原作页）。失败抛异常由上层提示。
  static Future<void> openUrl(String url) async {
    await _channel.invokeMethod<bool>('openUrl', {'url': url});
  }

  /// 保存单图到系统相册（可指定格式/质量，原生层转码），返回显示名。
  static Future<String> saveToGallery(String path,
      {String? format, int quality = 92}) async {
    final name = await _channel.invokeMethod<String>('saveToGallery', {
      'path': path,
      'name': _withFormat(_nameOf(path), format),
      'mime': _mimeFor(format, path),
      'format': format,
      'quality': quality,
    });
    AppLog.instance.info('保存', '已保存到相册 $name');
    return name ?? _nameOf(path);
  }

  /// 批量保存到相册，返回成功张数。逐张串行通道调用（原生转码），
  /// [onProgress] 按已处理张数回调、[isCancelled] 在张间检查；
  /// 不存在的文件由原生层报错跳过，不做同步 existsSync 预扫（审计 P1-8）。
  static Future<int> saveAllToGallery(List<String> paths,
      {String? format,
      int quality = 92,
      void Function(int done, int total)? onProgress,
      bool Function()? isCancelled}) async {
    var ok = 0;
    var done = 0;
    for (final p in paths) {
      if (isCancelled?.call() ?? false) break;
      try {
        await saveToGallery(p, format: format, quality: quality);
        ok++;
      } catch (e) {
        AppLog.instance.error('保存', '保存到相册失败 $p $e');
      }
      done++;
      onProgress?.call(done, paths.length);
    }
    return ok;
  }

  /// 导出单个文件到用户选择的位置。用户取消返回 false。
  static Future<bool> exportFile(String path,
      {String? suggestedName, String? format, int quality = 92}) async {
    final done = await _channel.invokeMethod<bool>('exportFile', {
      'path': path,
      'name': _withFormat(suggestedName ?? _nameOf(path), format),
      'mime': _mimeFor(format, path),
      'format': format,
      'quality': quality,
    });
    if (done == true) AppLog.instance.info('导出', '已导出 ${_nameOf(path)}');
    return done ?? false;
  }

  /// 批量导出：流式打包为 zip（store 无压缩，图片本身已压缩）后走 SAF。
  /// 边读边写临时文件，内存只保留中央目录元数据，全选数千张不 OOM。
  /// [onProgress] 按已打包张数回调；[isCancelled] 返回 true 时中止并
  /// 抛 [ExportCancelledException]，临时文件清理。用户取消 SAF 返回 false。
  static Future<bool> exportZip(List<String> paths, String zipName,
      {String? format,
      int quality = 92,
      void Function(int done, int total)? onProgress,
      bool Function()? isCancelled}) async {
    var effective = paths;
    if (format != null) {
      effective = [];
      for (var i = 0; i < paths.length; i++) {
        if (isCancelled?.call() ?? false) {
          throw const ExportCancelledException();
        }
        final converted = await _channel.invokeMethod<String>('convert', {
          'path': paths[i],
          'format': format,
          'quality': quality,
        });
        effective.add(converted ?? paths[i]);
        // 转格式与打包两阶段合并进度，避免进度条回退。
        onProgress?.call(i + 1, paths.length * 2);
      }
    }
    final tmp = File(
        '${Directory.systemTemp.path}/novelai_export_${DateTime.now().millisecondsSinceEpoch}.zip');
    try {
      await writeStoredZipStreaming(effective, tmp,
          onProgress: format == null
              ? onProgress
              : (done, total) =>
                  onProgress?.call(paths.length + done, paths.length * 2),
          isCancelled: isCancelled);
      return await exportFile(tmp.path, suggestedName: zipName);
    } finally {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }
}

/// 批量删除文件：异步分片执行（每片 [chunkSize] 个并发删、片间让出
/// 事件循环），UI 线程不再同步 deleteSync 数千文件冻结数秒（审计 P1-8）。
/// [onProgress] 按已处理数回调，[isCancelled] 在片间检查；
/// 返回已处理（尝试删除）的路径，调用方只把这些从索引移除，
/// 取消后未处理的文件与索引都保留。
Future<List<String>> deleteFilesChunked(List<String> paths,
    {int chunkSize = 50,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled}) async {
  final processed = <String>[];
  for (var i = 0; i < paths.length; i += chunkSize) {
    if (isCancelled?.call() ?? false) break;
    final chunk = paths.skip(i).take(chunkSize).toList();
    await Future.wait(chunk.map((p) async {
      try {
        await File(p).delete();
      } catch (_) {}
    }));
    processed.addAll(chunk);
    onProgress?.call(processed.length, paths.length);
    // 片间让帧：进度条能刷新，界面不冻结
    await Future<void>.delayed(Duration.zero);
  }
  return processed;
}

class ExportCancelledException implements Exception {
  const ExportCancelledException();
  @override
  String toString() => '导出已取消';
}

/// 最小 ZIP 流式写入（store 方法 + CRC32），避免引入 archive 依赖。
/// 每文件两遍流式读（先算 CRC/大小，再边读边写），峰值内存为单个
/// chunk + 中央目录元数据，与总字节数无关；旧版全内存拼装全选
/// 4931 张必 OOM（审计 P0）。返回实际打包张数（不存在的文件跳过）。
Future<int> writeStoredZipStreaming(List<String> paths, File out,
    {void Function(int done, int total)? onProgress,
    bool Function()? isCancelled}) async {
  if (paths.length > 0xFFFF) {
    throw Exception('一次最多导出 65535 张，请分批导出');
  }
  final sink = out.openWrite();
  final central = <({Uint8List name, int crc, int size, int offset})>[];
  final usedNames = <String>{};
  var offset = 0;

  Uint8List header(List<int> parts) => Uint8List.fromList(parts);
  void u16(List<int> b, int v) {
    b.add(v & 0xff);
    b.add((v >> 8) & 0xff);
  }

  void u32(List<int> b, int v) {
    b.add(v & 0xff);
    b.add((v >> 8) & 0xff);
    b.add((v >> 16) & 0xff);
    b.add((v >> 24) & 0xff);
  }

  try {
    var done = 0;
    for (final path in paths) {
      if (isCancelled?.call() ?? false) {
        throw const ExportCancelledException();
      }
      final file = File(path);
      if (!await file.exists()) {
        done++;
        onProgress?.call(done, paths.length);
        continue;
      }
      // 第一遍：流式算 CRC 与大小（local header 需先写两者）。
      var crc = 0xffffffff;
      var size = 0;
      await for (final chunk in file.openRead()) {
        if (isCancelled?.call() ?? false) {
          throw const ExportCancelledException();
        }
        crc = _crc32Update(crc, chunk);
        size += chunk.length;
      }
      crc ^= 0xffffffff;
      if (size > 0xFFFFFFFF || offset > 0xFFFFFFFF) {
        throw Exception('导出总大小超过 ZIP32 上限（4GB），请分批导出');
      }
      var name = path.split('/').last;
      var dedup = 1;
      while (usedNames.contains(name)) {
        final dot = name.lastIndexOf('.');
        name = dot > 0
            ? '${name.substring(0, dot)}_${dedup++}${name.substring(dot)}'
            : '${name}_${dedup++}';
      }
      usedNames.add(name);
      final nameBytes = Uint8List.fromList(utf8.encode(name));

      final local = <int>[];
      u32(local, 0x04034b50);
      u16(local, 20); // version needed
      u16(local, 0x0800); // UTF-8 flag
      u16(local, 0); // store
      u16(local, 0); // time
      u16(local, 0x21); // date 1980-01-01
      u32(local, crc);
      u32(local, size);
      u32(local, size);
      u16(local, nameBytes.length);
      u16(local, 0);
      sink.add(header(local));
      sink.add(nameBytes);
      // 第二遍：边读边写，不整文件入内存。
      await for (final chunk in file.openRead()) {
        if (isCancelled?.call() ?? false) {
          throw const ExportCancelledException();
        }
        sink.add(chunk);
      }
      central.add((name: nameBytes, crc: crc, size: size, offset: offset));
      offset += local.length + nameBytes.length + size;
      done++;
      onProgress?.call(done, paths.length);
    }
    var centralSize = 0;
    for (final c in central) {
      final rec = <int>[];
      u32(rec, 0x02014b50);
      u16(rec, 20);
      u16(rec, 20);
      u16(rec, 0x0800);
      u16(rec, 0);
      u16(rec, 0);
      u16(rec, 0x21);
      u32(rec, c.crc);
      u32(rec, c.size);
      u32(rec, c.size);
      u16(rec, c.name.length);
      u16(rec, 0); // extra
      u16(rec, 0); // comment
      u16(rec, 0); // disk
      u16(rec, 0); // internal attrs
      u32(rec, 0); // external attrs
      u32(rec, c.offset);
      sink.add(header(rec));
      sink.add(c.name);
      centralSize += rec.length + c.name.length;
    }
    final end = <int>[];
    u32(end, 0x06054b50);
    u16(end, 0);
    u16(end, 0);
    u16(end, central.length);
    u16(end, central.length);
    u32(end, centralSize);
    u32(end, offset);
    u16(end, 0);
    sink.add(header(end));
    await sink.flush();
    return central.length;
  } finally {
    await sink.close();
  }
}

final List<int> _crcTable = () {
  final table = List<int>.filled(256, 0);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c;
  }
  return table;
}();

int _crc32Update(int crc, List<int> data) {
  for (final b in data) {
    crc = _crcTable[(crc ^ b) & 0xff] ^ (crc >> 8);
  }
  return crc;
}
