import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';

/// 当前版本（与 pubspec.yaml 同步，发布时一起改）。
const String kAppVersion = '0.8.51';

class ReleaseInfo {
  final String tag; // v0.8.52
  final String version; // 0.8.52
  final String notes;
  final String apkUrl;
  final String apkName;
  final int apkSize;
  const ReleaseInfo({
    required this.tag,
    required this.version,
    required this.notes,
    required this.apkUrl,
    required this.apkName,
    required this.apkSize,
  });
}

/// GitHub Release 更新检查 + APK 下载安装（v0.8.51）。
/// 只查公开仓库 whjwwo/novelai-client 的 latest release，不带任何凭据。
class UpdateChecker {
  static const _channel = MethodChannel('novelai_client/update');
  static const _api =
      'https://api.github.com/repos/whjwwo/novelai-client/releases/latest';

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

  /// 查最新版；无新版/失败返回 null（失败原因记日志，不打扰用户）。
  static Future<ReleaseInfo?> check() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await client.getUrl(Uri.parse(_api));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'shuicangyu/$kAppVersion');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        AppLog.instance.warn('更新', '检查失败 HTTP ${resp.statusCode}');
        return null;
      }
      final body = await resp.transform(utf8.decoder).join();
      final json = jsonDecode(body) as Map<String, dynamic>;
      final tag = (json['tag_name'] ?? '') as String;
      final version = tag.replaceFirst(RegExp(r'^v'), '');
      if (version.isEmpty || !isNewer(version, kAppVersion)) {
        AppLog.instance.info('更新', '已是最新版（远端 $tag，本地 v$kAppVersion）');
        return null;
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
        AppLog.instance.warn('更新', '新版 $tag 无 APK 附件，跳过提示');
        return null;
      }
      return ReleaseInfo(
        tag: tag,
        version: version,
        notes: ((json['body'] ?? '') as String).trim(),
        apkUrl: (apk['browser_download_url'] ?? '') as String,
        apkName: (apk['name'] ?? 'app-release-$tag.apk') as String,
        apkSize: (apk['size'] as num?)?.toInt() ?? 0,
      );
    } catch (e) {
      AppLog.instance.warn('更新', '检查异常：$e');
      return null;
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
