import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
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

  /// 批量保存到相册，返回成功张数。
  static Future<int> saveAllToGallery(List<String> paths,
      {String? format, int quality = 92}) async {
    var ok = 0;
    for (final p in paths) {
      try {
        await saveToGallery(p, format: format, quality: quality);
        ok++;
      } catch (e) {
        AppLog.instance.error('保存', '保存到相册失败 $p $e');
      }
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

  /// 批量导出：打包为 zip（store 无压缩，图片本身已压缩）后走 SAF 选位置。
  /// 用户取消返回 false。
  static Future<bool> exportZip(List<String> paths, String zipName,
      {String? format, int quality = 92}) async {
    var effective = paths;
    if (format != null) {
      effective = [];
      for (final path in paths) {
        final converted = await _channel.invokeMethod<String>('convert', {
          'path': path,
          'format': format,
          'quality': quality,
        });
        effective.add(converted ?? path);
      }
    }
    final tmp = File(
        '${Directory.systemTemp.path}/novelai_export_${DateTime.now().millisecondsSinceEpoch}.zip');
    await tmp.writeAsBytes(await compute(buildStoredZip, effective));
    try {
      return await exportFile(tmp.path, suggestedName: zipName);
    } finally {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }
}

/// 最小 ZIP 写入（store 方法 + CRC32），避免引入 archive 依赖。
Uint8List buildStoredZip(List<String> paths) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  final usedNames = <String>{};
  var offset = 0;

  void u16(BytesBuilder b, int v) {
    b.addByte(v & 0xff);
    b.addByte((v >> 8) & 0xff);
  }

  void u32(BytesBuilder b, int v) {
    b.addByte(v & 0xff);
    b.addByte((v >> 8) & 0xff);
    b.addByte((v >> 16) & 0xff);
    b.addByte((v >> 24) & 0xff);
  }

  var count = 0;
  for (final path in paths) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final data = file.readAsBytesSync();
    var name = path.split('/').last;
    var dedup = 1;
    while (usedNames.contains(name)) {
      final dot = name.lastIndexOf('.');
      name = dot > 0
          ? '${name.substring(0, dot)}_${dedup++}${name.substring(dot)}'
          : '${name}_${dedup++}';
    }
    usedNames.add(name);
    final nameBytes = Uint8List.fromList(name.codeUnits);
    final crc = _crc32(data);

    final local = BytesBuilder();
    u32(local, 0x04034b50);
    u16(local, 20); // version needed
    u16(local, 0x0800); // UTF-8 flag
    u16(local, 0); // store
    u16(local, 0); // time
    u16(local, 0x21); // date 1980-01-01
    u32(local, crc);
    u32(local, data.length);
    u32(local, data.length);
    u16(local, nameBytes.length);
    u16(local, 0);
    local.add(nameBytes);
    final localBytes = local.toBytes();
    out.add(localBytes);
    out.add(data);

    u32(central, 0x02014b50);
    u16(central, 20);
    u16(central, 20);
    u16(central, 0x0800);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0x21);
    u32(central, crc);
    u32(central, data.length);
    u32(central, data.length);
    u16(central, nameBytes.length);
    u16(central, 0); // extra
    u16(central, 0); // comment
    u16(central, 0); // disk
    u16(central, 0); // internal attrs
    u32(central, 0); // external attrs
    u32(central, offset);
    central.add(nameBytes);

    offset += localBytes.length + data.length;
    count++;
  }
  final centralBytes = central.toBytes();
  out.add(centralBytes);
  final end = BytesBuilder();
  u32(end, 0x06054b50);
  u16(end, 0);
  u16(end, 0);
  u16(end, count);
  u16(end, count);
  u32(end, centralBytes.length);
  u32(end, offset);
  u16(end, 0);
  out.add(end.toBytes());
  return out.toBytes();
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

int _crc32(Uint8List data) {
  var crc = 0xffffffff;
  for (final b in data) {
    crc = _crcTable[(crc ^ b) & 0xff] ^ (crc >> 8);
  }
  return crc ^ 0xffffffff;
}
