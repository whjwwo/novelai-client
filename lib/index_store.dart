import 'dart:convert';
import 'dart:io';

/// index.json 原子写 + 备份 + 损坏留档（审计 P0：非原子全量重写，
/// 写一半被杀进程/断电即截断，4931 张元数据静默全丢）。
///
/// 写：先写 `index.json.tmp` 并 flush，再把现有 index 复制为
/// `index.json.bak`（经 bak.tmp + rename），最后 tmp rename 覆盖 index。
/// 任何时刻 index 与 bak 至少一份完整。
/// 读：index 解析失败时先把损坏文件复制留档为
/// `index.json.corrupt-<时间戳>`，再回退 bak；两者都坏才返回 null，
/// 且留档保留，绝不静默默认后被下次保存覆盖得无迹可寻。
class IndexLoadResult {
  final Map<String, dynamic>? data;
  final bool recoveredFromBackup;
  final String? archivedCorruptPath;
  const IndexLoadResult({
    this.data,
    this.recoveredFromBackup = false,
    this.archivedCorruptPath,
  });
}

Future<void> writeIndexAtomic(File file, String encoded) async {
  await file.parent.create(recursive: true);
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsString(encoded, flush: true);
  if (await file.exists()) {
    // 上一份成功版留作 bak：先复制到 bak.tmp 再 rename，避免 bak 写一半。
    final bakTmp = File('${file.path}.bak.tmp');
    await file.copy(bakTmp.path);
    await bakTmp.rename('${file.path}.bak');
  }
  await tmp.rename(file.path);
}

Future<Map<String, dynamic>?> _tryDecode(File f) async {
  try {
    if (!await f.exists()) return null;
    final decoded = jsonDecode(await f.readAsString());
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) {
      return decoded.map((k, v) => MapEntry('$k', v));
    }
    return null;
  } catch (_) {
    return null;
  }
}

Future<IndexLoadResult> loadIndexWithBackup(File file,
    {DateTime? now}) async {
  final bak = File('${file.path}.bak');
  if (!await file.exists()) {
    final fromBak = await _tryDecode(bak);
    return IndexLoadResult(
        data: fromBak, recoveredFromBackup: fromBak != null);
  }
  final data = await _tryDecode(file);
  if (data != null) return IndexLoadResult(data: data);
  // 主文件损坏：先留档再回退 bak，留档不删，供人工找回。
  String? archived;
  try {
    final ts = (now ?? DateTime.now()).millisecondsSinceEpoch;
    archived = '${file.path}.corrupt-$ts';
    await file.copy(archived);
  } catch (_) {
    archived = null;
  }
  final fromBak = await _tryDecode(bak);
  return IndexLoadResult(
    data: fromBak,
    recoveredFromBackup: fromBak != null,
    archivedCorruptPath: archived,
  );
}
