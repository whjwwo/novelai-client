import 'dart:convert';
import 'dart:io';

/// 共用 JSON 文件存储（审计附录3 P1-6）：设置之外的持久化
/// （presets / codex / favorites / 托盘 / 补全历史 / AI 助手 / 酒馆预设）
/// 统一走这里，杜绝「直写截断 + 损坏静默回空 + 下次保存覆盖」。
///
/// 写：串行链（并发 save 不互相踩 tmp）→ 写 `<file>.tmp` 并 flush →
/// 现有主文件若能解析则复制为 `<file>.bak`（上一份成功版）→
/// tmp rename 覆盖主文件。任何时刻主文件与 bak 至少一份完整。
///
/// 读：主文件解析失败时先把损坏文件复制留档为
/// `<file>.corrupt-<时间戳>`（不删，供人工找回），再回退 bak；
/// 两者都坏才返回空数据，但留档保留。留档失败时置 [writeBlocked]，
/// 之后的保存一律拒绝，绝不覆盖唯一一份（哪怕已损坏的）原件。
class JsonLoadResult {
  /// 解码结果；文件不存在或主/bak 都损坏时为 null。
  final Object? data;

  /// 主文件曾存在（哪怕损坏）。
  final bool existed;

  /// 主文件损坏（已尝试留档）。
  final bool corrupt;

  /// 数据来自 bak 回退。
  final bool recoveredFromBackup;

  /// 损坏留档路径（留档成功时）。
  final String? archivedCorruptPath;

  const JsonLoadResult({
    this.data,
    this.existed = false,
    this.corrupt = false,
    this.recoveredFromBackup = false,
    this.archivedCorruptPath,
  });
}

class JsonFileStore {
  JsonFileStore(File file) : _fileProvider = (() async => file);

  /// 文件路径需异步解析（如 path_provider 文档目录）时用这个，
  /// 解析结果缓存，只查一次。
  JsonFileStore.provider(Future<File> Function() provider)
      : _fileProvider = provider;

  final Future<File> Function() _fileProvider;
  Future<File>? _fileFuture;
  Future<void> _chain = Future.value();
  bool _writeBlocked = false;
  String? _lastArchivedPath;

  /// 损坏且留档失败：禁止覆盖保存，保住原件。
  bool get writeBlocked => _writeBlocked;

  /// 最近一次损坏留档路径（供上层提示用户）。
  String? get lastArchivedPath => _lastArchivedPath;

  Future<File> _file() => _fileFuture ??= _fileProvider();

  /// 串行执行：读/写/删都排同一条链，避免读到写一半的 tmp 切换瞬间
  /// 或并发写互相覆盖。链上单步失败不拖死后续。
  Future<T> _serial<T>(Future<T> Function() op) {
    final run = _chain.then((_) => op());
    _chain = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<JsonLoadResult> read() => _serial(_read);

  Future<JsonLoadResult> _read() async {
    final file = await _file();
    final bak = File('${file.path}.bak');
    if (!await file.exists()) {
      final fromBak = await _tryDecode(bak);
      return JsonLoadResult(
        data: fromBak.$1,
        recoveredFromBackup: fromBak.$2,
      );
    }
    final main = await _tryDecode(file);
    if (main.$2) return JsonLoadResult(data: main.$1, existed: true);
    // 主文件损坏：先留档，再回退 bak。
    String? archived;
    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      archived = '${file.path}.corrupt-$ts';
      await file.copy(archived);
      _lastArchivedPath = archived;
    } catch (_) {
      archived = null;
      // 留档失败：原件是唯一一份，禁止后续保存覆盖它。
      _writeBlocked = true;
    }
    final fromBak = await _tryDecode(bak);
    return JsonLoadResult(
      data: fromBak.$1,
      existed: true,
      corrupt: true,
      recoveredFromBackup: fromBak.$2,
      archivedCorruptPath: archived,
    );
  }

  /// 返回 (解码值, 是否成功)。空文件/纯空白视为损坏（截断残留），
  /// 不当作「无数据」静默放过。
  Future<(Object?, bool)> _tryDecode(File f) async {
    try {
      if (!await f.exists()) return (null, false);
      final text = await f.readAsString();
      if (text.trim().isEmpty) return (null, false);
      return (jsonDecode(text), true);
    } catch (_) {
      return (null, false);
    }
  }

  /// 串行原子写。成功返回 true；被 [writeBlocked] 拦下或 IO 失败
  /// 返回 false（不抛，调用方决定是否提示）。
  Future<bool> write(Object? json, {bool indent = false}) {
    return _serial(() async {
      if (_writeBlocked) return false;
      try {
        final file = await _file();
        await file.parent.create(recursive: true);
        final encoded = indent
            ? const JsonEncoder.withIndent('  ').convert(json)
            : jsonEncode(json);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(encoded, flush: true);
        if (await file.exists()) {
          // 上一份成功版留作 bak；现有主文件若已损坏则不拿它
          // 覆盖可能完好的旧 bak。
          final current = await _tryDecode(file);
          if (current.$2) {
            final bakTmp = File('${file.path}.bak.tmp');
            await file.copy(bakTmp.path);
            await bakTmp.rename('${file.path}.bak');
          }
        }
        await tmp.rename(file.path);
        return true;
      } catch (_) {
        return false;
      }
    });
  }

  /// 删除主文件与 bak（用户明确清空时用，如法典 clear）。
  /// 损坏留档不删。删除后解除写封锁。
  Future<void> delete() {
    return _serial(() async {
      final file = await _file();
      for (final p in [file.path, '${file.path}.bak']) {
        try {
          final f = File(p);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      _writeBlocked = false;
    });
  }
}
