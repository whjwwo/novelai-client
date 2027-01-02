import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';
import 'update_logic.dart';

/// 当前版本，单源：CI 构建时从 pubspec.yaml / git tag 注入
/// `--dart-define=APP_VERSION=x.y.z[-beta.N]`，本地与未注入构建用下面的默认值。
/// 改版本只改 pubspec.yaml 并同步这里的 defaultValue，不要在别处再写死版本号。
const String kAppVersion =
    String.fromEnvironment('APP_VERSION', defaultValue: '0.10.1-beta.8');

class ReleaseInfo {
  final String tag; // v0.8.52
  final String version; // 0.8.52
  final String notes;
  final String apkUrl;
  final String apkName;
  final int apkSize;
  final bool prerelease;

  /// GitHub asset 的 digest 字段，形如 `sha256:<64 位十六进制>`。
  /// 审计 P1-11：强制校验，无可用 digest 的 Release 一律拒绝下载/安装。
  final String? apkDigest;
  const ReleaseInfo({
    required this.tag,
    required this.version,
    required this.notes,
    required this.apkUrl,
    required this.apkName,
    required this.apkSize,
    this.prerelease = false,
    this.apkDigest,
  });
}

enum UpdateCheckStatus { updateAvailable, upToDate, noApkYet, failed }

class UpdateCheckResult {
  final UpdateCheckStatus status;
  final ReleaseInfo? info;
  final String? remoteTag;
  const UpdateCheckResult(this.status, {this.info, this.remoteTag});
}

/// GitHub Release 更新检查 + APK 下载安装（v0.8.51）。
/// 只查公开仓库 whjwwo/novelai-client 的 latest release，不带任何凭据。
class UpdateChecker {
  static const _channel = MethodChannel('novelai_client/update');
  static const _apiLatest =
      'https://api.github.com/repos/whjwwo/novelai-client/releases/latest';
  static const _apiList =
      'https://api.github.com/repos/whjwwo/novelai-client/releases?per_page=10';

  /// 解析完整 semver：主版本段 + 可选预发布标识（`-beta.N` 等）。
  /// 构建元数据（`+85`）按 semver 规则不参与比较，`v` 前缀容忍。
  static ({List<int> core, List<String> pre}) _parse(String v) {
    var s = v.trim().replaceFirst(RegExp(r'^v'), '');
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus);
    final dash = s.indexOf('-');
    final corePart = dash >= 0 ? s.substring(0, dash) : s;
    final prePart = dash >= 0 ? s.substring(dash + 1) : '';
    return (
      core: corePart
          .split('.')
          .map((e) => int.tryParse(e.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
          .toList(),
      pre: prePart.isEmpty ? const <String>[] : prePart.split('.'),
    );
  }

  /// 完整 semver 比较：先比主版本；同主版本正式版 > 预发布版
  /// （0.9.0 > 0.9.0-beta.99）；预发布标识逐段比，纯数字段按数值比
  /// （beta.10 > beta.2），数字段 < 字母段，前缀相同时段少者小。
  /// 返回 >0 表示 [a] 更新，<0 表示 [b] 更新，0 相等。
  static int compareVersions(String a, String b) {
    final pa = _parse(a), pb = _parse(b);
    for (var i = 0; i < 3; i++) {
      final av = i < pa.core.length ? pa.core[i] : 0;
      final bv = i < pb.core.length ? pb.core[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }
    if (pa.pre.isEmpty && pb.pre.isEmpty) return 0;
    if (pa.pre.isEmpty) return 1; // 正式版 > beta
    if (pb.pre.isEmpty) return -1;
    final n = pa.pre.length > pb.pre.length ? pa.pre.length : pb.pre.length;
    for (var i = 0; i < n; i++) {
      if (i >= pa.pre.length) return -1;
      if (i >= pb.pre.length) return 1;
      final ai = pa.pre[i], bi = pb.pre[i];
      if (ai == bi) continue;
      final an = int.tryParse(ai), bn = int.tryParse(bi);
      if (an != null && bn != null) return an.compareTo(bn);
      if (an != null) return -1; // 数字段 < 字母段（semver 规则）
      if (bn != null) return 1;
      return ai.compareTo(bi);
    }
    return 0;
  }

  static bool isNewer(String remote, String local) =>
      compareVersions(remote, local) > 0;

  /// 兼容旧调用：只取新版信息。
  static Future<ReleaseInfo?> check({bool preview = true}) async =>
      (await checkDetailed(preview: preview)).info;

  /// 查最新版并区分状态：失败/新版附件未上传不能误报「已是最新版」，
  /// 发布流程先发 Release 后补 APK 时尤其如此，调用方应稍后重试。
  static Future<UpdateCheckResult> checkDetailed({bool preview = true}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final req =
          await client.getUrl(Uri.parse(preview ? _apiList : _apiLatest));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'shuicangyu/$kAppVersion');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        AppLog.instance.warn('更新', '检查失败 HTTP ${resp.statusCode}');
        return const UpdateCheckResult(UpdateCheckStatus.failed);
      }
      final body = await resp.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      // 预览通道：列表含 prerelease，取版本号最高的一条；正式通道 latest 已排除 prerelease。
      Map<String, dynamic> json;
      if (decoded is List) {
        final items = decoded
            .whereType<Map<String, dynamic>>()
            .where((e) =>
                e['draft'] != true &&
                ((e['tag_name'] ?? '') as String).isNotEmpty)
            .toList()
          ..sort((a, b) => compareVersions(
              (b['tag_name'] as String).replaceFirst(RegExp(r'^v'), ''),
              (a['tag_name'] as String).replaceFirst(RegExp(r'^v'), '')));
        if (items.isEmpty) {
          return const UpdateCheckResult(UpdateCheckStatus.failed);
        }
        json = items.first;
      } else {
        json = decoded as Map<String, dynamic>;
      }
      final tag = (json['tag_name'] ?? '') as String;
      final version = tag.replaceFirst(RegExp(r'^v'), '');
      if (version.isEmpty || !isNewer(version, kAppVersion)) {
        AppLog.instance.info('更新', '已是最新版（远端 $tag，本地 v$kAppVersion）');
        return UpdateCheckResult(UpdateCheckStatus.upToDate, remoteTag: tag);
      }
      final assets = (json['assets'] as List?) ?? const [];
      Map<String, dynamic>? apk;
      for (final a in assets.whereType<Map<String, dynamic>>()) {
        if ((a['name'] as String? ?? '').toLowerCase().endsWith('.apk')) {
          apk = a;
          break;
        }
      }
      if (apk == null) {
        AppLog.instance.warn('更新', '新版 $tag APK 附件尚未上传，稍后重试');
        return UpdateCheckResult(UpdateCheckStatus.noApkYet, remoteTag: tag);
      }
      final info = ReleaseInfo(
        tag: tag,
        version: version,
        notes: ((json['body'] ?? '') as String).trim(),
        apkUrl: (apk['browser_download_url'] ?? '') as String,
        apkName: (apk['name'] ?? 'app-release-$tag.apk') as String,
        apkSize: (apk['size'] as num?)?.toInt() ?? 0,
        prerelease: json['prerelease'] == true,
        apkDigest: (apk['digest'] as String?)?.trim().isNotEmpty == true
            ? (apk['digest'] as String).trim()
            : null,
      );
      // 审计 P1-11：digest/host/文件名/大小任一不合规，整条更新拒绝。
      final invalid = validateReleaseInfo(info);
      if (invalid != null) {
        AppLog.instance.warn('更新', '新版 $tag 附件校验不通过（$invalid），拒绝更新');
        return UpdateCheckResult(UpdateCheckStatus.failed, remoteTag: tag);
      }
      return UpdateCheckResult(UpdateCheckStatus.updateAvailable,
          remoteTag: tag, info: info);
    } catch (e) {
      AppLog.instance.warn('更新', '检查异常：$e');
      return const UpdateCheckResult(UpdateCheckStatus.failed);
    } finally {
      client.close(force: true);
    }
  }

  /// 附件合规校验（审计 P1-11，单测入口）：合规返回 null，
  /// 否则返回拒绝原因。强制 digest + host 白名单 + 安全文件名 + 大小可信。
  static String? validateReleaseInfo(ReleaseInfo info) {
    if (expectedSha256(info.apkDigest) == null) return '缺少 SHA-256 digest';
    if (!isAllowedApkUrl(info.apkUrl)) return '下载地址 host 不在白名单';
    if (!isSafeApkName(info.apkName)) return '附件文件名不安全';
    if (!isPlausibleApkSize(info.apkSize)) return '附件大小异常';
    return null;
  }

  /// 流式计算文件 SHA-256（不整包读进内存，APK 几十 MB 也没压力）。
  static Future<String> _sha256OfFile(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  /// 校验文件哈希与 Release digest 是否一致。
  /// 审计 P1-11：无可用 digest 直接判不匹配（强制校验，不跳过）；
  /// 不匹配返回 false，由调用方删文件并决定抛错还是重下。
  static Future<bool> _digestMatches(File file, ReleaseInfo info) async {
    final expected = expectedSha256(info.apkDigest);
    if (expected == null) {
      AppLog.instance.warn('更新', '${info.apkName} 无 SHA-256 digest，拒绝使用');
      return false;
    }
    final actual = await _sha256OfFile(file);
    if (actual == expected) {
      AppLog.instance.info('更新', '${info.apkName} SHA-256 校验通过');
      return true;
    }
    AppLog.instance
        .warn('更新', '${info.apkName} SHA-256 不匹配（期望 $expected，实际 $actual）');
    return false;
  }

  /// 下载 APK 到外部文件目录 updates/（FileProvider 可共享），带进度回调。
  /// 已有完整文件先校验哈希再复用（授权安装权限后回来不用重下）；
  /// 复用文件哈希不对则删掉重下，刚下载的文件哈希不对则删掉并抛错。
  static Future<File> download(
    ReleaseInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    // 下载入口再验一遍（防调用方绕过 check 直接构造 ReleaseInfo）。
    final invalid = validateReleaseInfo(info);
    if (invalid != null) {
      throw StateError('更新附件校验不通过（$invalid），已拒绝下载');
    }
    final base = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/updates');
    await dir.create(recursive: true);
    final file = File('${dir.path}/${info.apkName}');
    if (await file.exists() &&
        info.apkSize > 0 &&
        await file.length() == info.apkSize) {
      if (await _digestMatches(file, info)) {
        onProgress?.call(1);
        return file;
      }
      // 本地残留文件已损坏/被替换：删掉走正常下载，不让用户白点一次。
      await file.delete().catchError((_) => file);
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.getUrl(Uri.parse(info.apkUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'shuicangyu/$kAppVersion');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw HttpException('下载失败 HTTP ${resp.statusCode}');
      }
      // 大小上限（审计 P1-11）：声明大小与 apkSize 不符、或流式接收
      // 超过上限，立即中止删文件，防填盘/被替换成大文件。
      final cap = downloadByteCap(info.apkSize);
      if (resp.contentLength > cap) {
        throw StateError('APK 大小异常（声明 ${resp.contentLength} 字节，'
            '上限 $cap），已拒绝下载');
      }
      final total = resp.contentLength > 0 ? resp.contentLength : info.apkSize;
      final sink = file.openWrite();
      var received = 0;
      try {
        await for (final chunk in resp) {
          received += chunk.length;
          if (received > cap) {
            throw StateError('APK 下载超过大小上限 $cap 字节，已中止');
          }
          sink.add(chunk);
          if (total > 0) onProgress?.call(received / total);
        }
      } catch (_) {
        await sink.close().catchError((_) {});
        await file.delete().catchError((_) => file);
        rethrow;
      }
      await sink.close();
      if (received != info.apkSize) {
        await file.delete().catchError((_) => file);
        throw StateError('APK 大小不符（收到 $received 字节，'
            '应为 ${info.apkSize}），已删除，请重新下载');
      }
      AppLog.instance.info('更新', 'APK 下载完成 ${info.apkName} $received 字节');
      if (!await _digestMatches(file, info)) {
        await file.delete().catchError((_) => file);
        throw StateError('APK 校验失败：下载文件与 GitHub Release 的 '
            'SHA-256 不一致，已删除损坏文件，请重新下载');
      }
      return file;
    } finally {
      client.close(force: true);
    }
  }

  /// 调起系统安装器。返回 'ok' / 'need_permission'（已跳安装权限设置页）。
  static Future<String> install(File apk) async {
    try {
      final r =
          await _channel.invokeMethod<String>('installApk', {'path': apk.path});
      return r ?? 'ok';
    } catch (e) {
      AppLog.instance.warn('更新', '调起安装失败：$e');
      return 'error';
    }
  }
}
