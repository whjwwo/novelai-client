import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';

/// 当前版本（与 pubspec.yaml 同步，发布时一起改）。
const String kAppVersion = '0.8.54'; // 必须与 pubspec.yaml version 同步

class ReleaseInfo {
  final String tag; // v0.8.52
  final String version; // 0.8.52
  final String notes;
  final String apkUrl;
  final String apkName;
  final int apkSize;
  final bool prerelease;
  const ReleaseInfo({
    required this.tag,
    required this.version,
    required this.notes,
    required this.apkUrl,
    required this.apkName,
    required this.apkSize,
    this.prerelease = false,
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

  static List<int> _parse(String v) => v
      .replaceFirst(RegExp(r'^v'), '')
      .split('.')
      .map((e) => int.tryParse(e.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList();

  static bool isNewer(String remote, String local) {
    final r = _parse(remote), l = _parse(local);
    for (var i = 0; i < 3; i++) {
      final rv = i < r.length ? r[i] : 0;
      final lv = i < l.length ? l[i] : 0;
      if (rv != lv) return rv > lv;
    }
    return false;
  }

  /// 兼容旧调用：只取新版信息。
  static Future<ReleaseInfo?> check({bool preview = true}) async =>
      (await checkDetailed(preview: preview)).info;

  /// 查最新版并区分状态：失败/新版附件未上传不能误报「已是最新版」，
  /// 发布流程先发 Release 后补 APK 时尤其如此，调用方应稍后重试。
  static Future<UpdateCheckResult> checkDetailed({bool preview = true}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await client.getUrl(Uri.parse(preview ? _apiList : _apiLatest));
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
        final items = decoded.whereType<Map<String, dynamic>>().where((e) =>
            e['draft'] != true &&
            ((e['tag_name'] ?? '') as String).isNotEmpty).toList()
          ..sort((a, b) => isNewer(
                  (a['tag_name'] as String).replaceFirst(RegExp(r'^v'), ''),
                  (b['tag_name'] as String).replaceFirst(RegExp(r'^v'), ''))
              ? -1
              : 1);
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
      return UpdateCheckResult(UpdateCheckStatus.updateAvailable,
          remoteTag: tag,
          info: ReleaseInfo(
        tag: tag,
        version: version,
        notes: ((json['body'] ?? '') as String).trim(),
        apkUrl: (apk['browser_download_url'] ?? '') as String,
        apkName: (apk['name'] ?? 'app-release-$tag.apk') as String,
        apkSize: (apk['size'] as num?)?.toInt() ?? 0,
        prerelease: json['prerelease'] == true,
      ));
    } catch (e) {
      AppLog.instance.warn('更新', '检查异常：$e');
      return const UpdateCheckResult(UpdateCheckStatus.failed);
    } finally {
      client.close(force: true);
    }
  }

  /// 下载 APK 到外部文件目录 updates/（FileProvider 可共享），带进度回调。
  /// 已有完整文件直接复用（授权安装权限后回来不用重下）。
  static Future<File> download(
    ReleaseInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    final base = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/updates');
    await dir.create(recursive: true);
    final file = File('${dir.path}/${info.apkName}');
    if (await file.exists() &&
        info.apkSize > 0 &&
        await file.length() == info.apkSize) {
      onProgress?.call(1);
      return file;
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
      final total = resp.contentLength > 0 ? resp.contentLength : info.apkSize;
      final sink = file.openWrite();
      var received = 0;
      await for (final chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call(received / total);
      }
      await sink.close();
      AppLog.instance.info('更新', 'APK 下载完成 ${info.apkName} $received 字节');
      return file;
    } finally {
      client.close(force: true);
    }
  }

  /// 调起系统安装器。返回 'ok' / 'need_permission'（已跳安装权限设置页）。
  static Future<String> install(File apk) async {
    try {
      final r = await _channel.invokeMethod<String>(
          'installApk', {'path': apk.path});
      return r ?? 'ok';
    } catch (e) {
      AppLog.instance.warn('更新', '调起安装失败：$e');
      return 'error';
    }
  }
}
