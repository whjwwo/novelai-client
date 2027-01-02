import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'app_log.dart';

/// 擦除后检测结果。
class MetadataCheck {
  /// 原始元数据（含负面提示词、EXIF、Stealth 隐写）是否已擦净。
  final bool passed;

  /// 是否已写入用户自定义的擦除后元数据。
  final bool customWritten;

  /// 逐项检测记录（日志与界面展示共用）。
  final List<String> items;

  /// 残留项（passed=false 时非空）。
  final List<String> residuals;

  const MetadataCheck({
    required this.passed,
    required this.customWritten,
    required this.items,
    required this.residuals,
  });

  String get summary => passed
      ? (customWritten ? '已擦除 · 检测通过（自定义元数据已写入）' : '已擦除 · 检测通过')
      : '擦除残留警告：${residuals.join('、')}';
}

/// 擦除检测与自定义元数据写入（Dart 层第二道防线）。
///
/// 原生管线已剔除全部 PNG 文本块（正面/负面都在 Comment/Description 里）、
/// EXIF 并擦洗 Stealth alpha 隐写；这里在擦除完成后独立回读验证：
/// 1. 扫描 PNG 块：文本块（tEXt/iTXt/zTXt）、eXIf 等禁用块有无残留；
/// 2. 解码扫描 alpha 通道 LSB，查 NovelAI Stealth 隐写头；
/// 3. 若发现块残留，自动重试剔除一次再复检；
/// 4. 用户开启「自定义擦除后提示词」时，写入自定义 Description/Comment，
///    复检时把与自定义内容完全一致的块视为预期内容，不算残留；
///    其余任何文本/EXIF/隐写仍判残留。
class MetadataGuard {
  static const Set<String> _forbidden = {
    'tEXt', 'iTXt', 'zTXt', 'eXIf', 'tIME', 'iCCP', 'sRGB', 'gAMA',
    'cHRM', 'sBIT', 'bKGD', 'hIST', 'pHYs', 'sPLT', 'oFFs',
    'pCAL', 'sCAL', 'fRAc', 'gIFg', 'gIFt', 'gIFx',
  };

  static const List<String> _stealthMagics = [
    'novelai/stealth',
    'stealth_pnginfo',
    'stealth_pngcomp',
    'novelai',
  ];

  /// 对已擦除的 PNG 执行检测（必要时重试剔除），并按设置写入自定义元数据。
  static Future<MetadataCheck> enforce({
    required String path,
    required bool customEnabled,
    required String customPositive,
    required String customNegative,
  }) async {
    final items = <String>[];
    final residuals = <String>[];
    var customWritten = false;

    var bytes = await File(path).readAsBytes();
    var chunks = _parseChunks(bytes);
    if (chunks == null) {
      items.add('文件不是 PNG，无法做块级检测');
      residuals.add('非 PNG 文件');
      _log(items, residuals);
      return MetadataCheck(
          passed: false,
          customWritten: false,
          items: items,
          residuals: residuals);
    }

    // 1) 块扫描 + 残留自动重试剔除
    var forbidden = chunks.where((c) => _forbidden.contains(c.type)).toList();
    if (forbidden.isEmpty) {
      items.add('PNG 块扫描：无文本/EXIF 等元数据块（正面、负面均无残留）');
    } else {
      items.add(
          'PNG 块扫描：发现残留块 ${forbidden.map((c) => c.type).toSet().join(',')}，自动重试剔除');
      bytes = _rewrite(bytes, chunks, dropForbidden: true);
      await File(path).writeAsBytes(bytes, flush: true);
      chunks = _parseChunks(bytes)!;
      forbidden = chunks.where((c) => _forbidden.contains(c.type)).toList();
      if (forbidden.isEmpty) {
        items.add('重试剔除后复检：元数据块已清零');
      } else {
        residuals.add('元数据块残留 ${forbidden.map((c) => c.type).toSet().join(',')}');
        items.add('重试剔除后仍残留：${residuals.last}');
      }
    }

    // 2) Stealth alpha LSB 隐写扫描（超大图跳过 Dart 全图解码，以原生验证为准）
    final dims = _pngDims(bytes);
    final tooBig = dims != null && dims.$1 * dims.$2 > 20000000;
    final stealth = tooBig ? '' : await _scanStealth(bytes);
    if (tooBig) items.add('Stealth 隐写扫描：图片过大跳过 Dart 解码，以原生回读验证为准');
    if (stealth == null) {
      items.add('Stealth 隐写扫描：alpha LSB 无隐写头');
    } else if (stealth.isEmpty) {
      // 原生管线已做过 Stealth 回读验证；Dart 解码异常不误报残留，只记录
      items.add('Stealth 隐写扫描：Dart 解码异常，以原生回读验证为准');
    } else {
      residuals.add('Stealth 隐写头残留（$stealth）');
      items.add('Stealth 隐写扫描：发现隐写头 $stealth');
    }

    // 3) 自定义擦除后元数据写入 + 复检区分
    if (customEnabled) {
      final expected = _expectedCustom(customPositive, customNegative);
      bytes = _rewrite(bytes, chunks,
          dropForbidden: true, insertText: expected);
      await File(path).writeAsBytes(bytes, flush: true);
      customWritten = true;
      items.add(
          '自定义元数据已写入：正面「${_preview(customPositive)}」负面「${_preview(customNegative)}」');
      // 复检：与自定义完全一致的块是预期内容，其余禁用块判残留
      final after = _parseChunks(bytes)!;
      final unexpected = <String>[];
      for (final c in after.where((c) => _forbidden.contains(c.type))) {
        final kv = _textChunkValue(c);
        final ok = c.type == 'tEXt' &&
            kv != null &&
            expected[kv.$1] == kv.$2;
        if (!ok) unexpected.add(c.type);
      }
      if (unexpected.isEmpty) {
        items.add('写入后复检：仅含自定义元数据，无原始残留');
      } else {
        residuals.add('自定义写入后仍有原始块残留 ${unexpected.toSet().join(',')}');
        items.add('写入后复检：${residuals.last}');
      }
    } else {
      items.add('自定义擦除后提示词未开启：纯擦除，不写入任何元数据');
    }

    _log(items, residuals);
    return MetadataCheck(
      passed: residuals.isEmpty,
      customWritten: customWritten,
      items: items,
      residuals: residuals,
    );
  }

  /// 回读图片文件里实际显示的元数据（画廊详情展示擦除效果用）：
  /// 纯擦除返回 hasMeta=false；自定义擦除返回填写的正面/负面；
  /// 未擦除原图返回其原始正面/负面。非 PNG 或读失败返回 null。
  static Future<({bool hasMeta, String positive, String negative})?>
      readDisplay(String path) async {
    try {
      // 只读头部 8MB 找文本块（元数据块在 IDAT 前），避免大图整文件读入
      final raf = await File(path).open();
      final bytes = await raf.read(8 * 1024 * 1024);
      await raf.close();
      final chunks = _parseChunks(bytes);
      if (chunks == null) return null;
      String? description;
      String? comment;
      for (final c in chunks) {
        if (!_forbidden.contains(c.type)) continue;
        final kv = _textChunkValue(c);
        if (kv == null) continue;
        if (kv.$1 == 'Description') description = kv.$2;
        if (kv.$1 == 'Comment') comment = kv.$2;
      }
      var pos = description ?? '';
      var neg = '';
      if (comment != null && comment.isNotEmpty) {
        try {
          final j = jsonDecode(comment);
          if (j is Map) {
            if ((j['prompt'] ?? '').toString().isNotEmpty) {
              pos = j['prompt'].toString();
            }
            neg = (j['uc'] ?? '').toString();
          }
        } catch (e) {
          AppLog.instance
              .warn('擦除检测', 'Comment 元数据解析失败：${e.runtimeType}');
        }
      }
      return (
        hasMeta: description != null || comment != null,
        positive: pos,
        negative: neg
      );
    } catch (e) {
      AppLog.instance.warn('擦除检测', '元数据回读失败：${e.runtimeType}');
      return null;
    }
  }

  static void _log(List<String> items, List<String> residuals) {
    for (final i in items) {
      AppLog.instance.info('擦除检测', i);
    }
    if (residuals.isEmpty) {
      AppLog.instance.info('擦除检测', '结论：已擦除 · 检测通过');
    } else {
      AppLog.instance.warn('擦除检测', '结论：残留警告 ${residuals.join('、')}');
    }
  }

  static String _preview(String s) =>
      s.length <= 24 ? s : '${s.substring(0, 24)}…';

  /// 自定义元数据：Description=正面，Comment=JSON{prompt, uc}，
  /// 与 NovelAI 读图工具的解析格式一致，看到的是用户填写的内容。
  static Map<String, String> _expectedCustom(String pos, String neg) {
    if (pos.isEmpty && neg.isEmpty) return {};
    return {
      if (pos.isNotEmpty) 'Description': pos,
      'Comment': jsonEncode({'prompt': pos, 'uc': neg}),
    };
  }

  // ------------------------------------------------------------ PNG 块

  static (int, int)? _pngDims(Uint8List b) {
    if (b.length < 24) return null;
    int be32(int o) => (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
    return (be32(16), be32(20));
  }

  static const List<int> _signature = [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A
  ];

  static List<_Chunk>? _parseChunks(Uint8List bytes) {
    if (bytes.length < 8) return null;
    for (var i = 0; i < 8; i++) {
      if (bytes[i] != _signature[i]) return null;
    }
    final chunks = <_Chunk>[];
    var offset = 8;
    while (offset + 12 <= bytes.length) {
      final length = (bytes[offset] << 24) |
          (bytes[offset + 1] << 16) |
          (bytes[offset + 2] << 8) |
          bytes[offset + 3];
      if (length < 0 || offset + 12 + length > bytes.length) break;
      final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
      chunks.add(_Chunk(type, offset, 12 + length,
          Uint8List.sublistView(bytes, offset + 8, offset + 8 + length)));
      offset += 12 + length;
      if (type == 'IEND') break;
    }
    return chunks.isEmpty ? null : chunks;
  }

  /// 重写 PNG：可剔除禁用块，可在 IHDR 后插入 tEXt 自定义块。
  static Uint8List _rewrite(Uint8List bytes, List<_Chunk> chunks,
      {bool dropForbidden = false, Map<String, String>? insertText}) {
    final out = BytesBuilder();
    out.add(_signature);
    var inserted = false;
    for (final c in chunks) {
      if (dropForbidden && _forbidden.contains(c.type)) continue;
      out.add(Uint8List.sublistView(bytes, c.start, c.start + c.total));
      if (!inserted && c.type == 'IHDR' && insertText != null) {
        insertText.forEach((k, v) => out.add(_textChunk(k, v)));
        inserted = true;
      }
    }
    return out.toBytes();
  }

  static Uint8List _textChunk(String keyword, String value) {
    final data = BytesBuilder()
      ..add(latin1.encode(keyword))
      ..addByte(0)
      ..add(utf8.encode(value));
    final body = data.toBytes();
    final out = BytesBuilder();
    final len = body.length;
    out.add([(len >> 24) & 0xFF, (len >> 16) & 0xFF, (len >> 8) & 0xFF, len & 0xFF]);
    final typeAndData = BytesBuilder()
      ..add(ascii.encode('tEXt'))
      ..add(body);
    final td = typeAndData.toBytes();
    out.add(td);
    final crc = _crc32(td);
    out.add([
      (crc >> 24) & 0xFF,
      (crc >> 16) & 0xFF,
      (crc >> 8) & 0xFF,
      crc & 0xFF
    ]);
    return out.toBytes();
  }

  /// 解析文本块 keyword/value（tEXt 直读，iTXt/zTXt 尽力解析）。
  static (String, String)? _textChunkValue(_Chunk c) {
    try {
      final data = c.data;
      final zero = data.indexOf(0);
      if (zero <= 0) return null;
      final keyword = latin1.decode(data.sublist(0, zero));
      switch (c.type) {
        case 'tEXt':
          return (keyword, utf8.decode(data.sublist(zero + 1),
              allowMalformed: true));
        case 'zTXt':
          final raw = ZLibDecoder().convert(data.sublist(zero + 2));
          return (keyword, utf8.decode(raw, allowMalformed: true));
        case 'iTXt':
          var p = zero + 1;
          final compressed = data[p] == 1;
          p += 2;
          p = data.indexOf(0, p) + 1; // language
          p = data.indexOf(0, p) + 1; // translated keyword
          List<int> raw = data.sublist(p);
          if (compressed) raw = ZLibDecoder().convert(raw);
          return (keyword, utf8.decode(raw, allowMalformed: true));
      }
    } catch (e) {
      AppLog.instance.warn('擦除检测', '文本块解析失败：${e.runtimeType}');
      return null;
    }
    return null;
  }

  static final List<int> _crcTable = _buildCrcTable();

  static List<int> _buildCrcTable() {
    final table = List<int>.filled(256, 0);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
      }
      table[n] = c;
    }
    return table;
  }

  static int _crc32(Uint8List data) {
    var crc = 0xFFFFFFFF;
    for (final b in data) {
      crc = _crcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
    }
    return crc ^ 0xFFFFFFFF;
  }

  // ------------------------------------------------------------ Stealth

  /// 返回隐写头字符串；无隐写返回 null；解码失败返回空串。
  static Future<String?> _scanStealth(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      codec.dispose();
      if (data == null) return '';
      final rgba = data.buffer.asUint8List();
      final pixelCount = rgba.length ~/ 4;
      final n = pixelCount < 8192 ? pixelCount : 8192;
      final bits = List<int>.generate(n, (i) => rgba[i * 4 + 3] & 1);
      for (final msbFirst in [true, false]) {
        final out = Uint8List(bits.length ~/ 8);
        for (var i = 0; i < out.length; i++) {
          var v = 0;
          for (var j = 0; j < 8; j++) {
            final bit = bits[i * 8 + j];
            v = msbFirst ? (v << 1) | bit : v | (bit << j);
          }
          out[i] = v;
        }
        final text = latin1.decode(out).toLowerCase();
        for (final magic in _stealthMagics) {
          if (text.contains(magic)) return magic;
        }
      }
      return null;
    } catch (e) {
      AppLog.instance.warn('擦除检测', '隐写扫描失败：${e.runtimeType}');
      return '';
    }
  }
}

class _Chunk {
  final String type;
  final int start;
  final int total;
  final Uint8List data;
  const _Chunk(this.type, this.start, this.total, this.data);
}
