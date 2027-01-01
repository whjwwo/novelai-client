import 'package:flutter/services.dart';

import 'app_log.dart';

/// 后台生成权限状态（设置页实时显示）。
class BackgroundPermState {
  /// 通知权限 + 通知总开关 + 完成渠道均可用。
  final bool notifications;

  /// 已加入电池优化白名单（不受系统省电冻结）。
  final bool batteryWhitelist;

  /// 相册（读图）权限已授予（beta.9 真检测，不再假「检测中」）。
  final bool media;

  final int sdk;
  final String manufacturer;

  const BackgroundPermState({
    required this.notifications,
    required this.batteryWhitelist,
    this.media = false,
    required this.sdk,
    required this.manufacturer,
  });

  bool get isXiaomi =>
      manufacturer.toLowerCase().contains('xiaomi') ||
      manufacturer.toLowerCase().contains('redmi');
}

/// 后台生成原生桥（v0.8.36）：前台服务保活 + 进度/完成通知 + 权限跳转。
///
/// 生成全程（文生图/图生图/批量/局部重绘/自动超分）由主页调用
/// [start]/[update]/[stop]；切后台或锁屏时进程由前台服务保活，
/// 生成不中断。完成通知只在 App 不在前台时发（主页判断），
/// 前台时沿用应用内 Toast，不重复打扰。
class BackgroundGen {
  BackgroundGen._();

  static const _channel = MethodChannel('novelai_client/background');

  static bool _running = false;
  static bool get running => _running;

  /// 引用计数：生成与超分可重叠，先结束的一方不能停掉另一方的保活。
  static int _refs = 0;

  static DateTime? _lastUpdate;

  /// 启动前台服务（常驻进度通知）。失败只记日志，生成照常进行。
  static Future<void> start(String title, String text) async {
    _refs++;
    if (_running) {
      update(title, text);
      return;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('startService', {
        'title': title,
        'text': text,
        'progress': -1,
      }).timeout(const Duration(seconds: 5));
      _running = ok ?? false;
      if (!_running) _refs = 0;
      _lastUpdate = DateTime.now();
      AppLog.instance.info('后台生成', '前台服务启动=${_running} $title');
    } catch (e) {
      _running = false;
      _refs = 0;
      AppLog.instance.warn('后台生成', '前台服务启动失败（生成继续，无保活）：$e');
      // 超时时原生侧可能已启动：补停一次防常驻通知残留（失败忽略）
      try {
        await _channel
            .invokeMethod<bool>('stopService')
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }

  /// 更新常驻通知进度（0-100，-1 不确定进度）。节流 800ms 防通知刷屏。
  static void update(String title, String text, {int progress = -1}) {
    if (!_running) return;
    final now = DateTime.now();
    final last = _lastUpdate;
    if (last != null &&
        now.difference(last).inMilliseconds < 800 &&
        progress < 100) {
      return;
    }
    _lastUpdate = now;
    _channel
        .invokeMethod<bool>('updateProgress', {
          'title': title,
          'text': text,
          'progress': progress,
        })
        .then((_) {}, onError: (_) {});
  }

  /// 停止前台服务（生成结束/取消/失败都调）。
  static Future<void> stop() async {
    if (_refs > 0) _refs--;
    if (_refs > 0 || !_running) return;
    _running = false;
    try {
      await _channel
          .invokeMethod<bool>('stopService')
          .timeout(const Duration(seconds: 5));
      AppLog.instance.info('后台生成', '前台服务已停止');
    } catch (_) {}
  }

  /// 生成完成/失败通知（带缩略图，点按回 App）。
  static Future<void> notifyResult(String title, String text,
      {String? imagePath}) async {
    try {
      await _channel.invokeMethod<bool>('notifyResult', {
        'title': title,
        'text': text,
        'imagePath': imagePath,
      }).timeout(const Duration(seconds: 5));
      AppLog.instance.info('后台生成', '已发通知：$title');
    } catch (e) {
      AppLog.instance.warn('后台生成', '通知发送失败：$e');
    }
  }

  /// 检测通知权限与电池白名单状态。
  static Future<BackgroundPermState?> checkPermissions() async {
    try {
      final m = await _channel
          .invokeMapMethod<String, dynamic>('checkPermissions');
      if (m == null) return null;
      return BackgroundPermState(
        notifications: m['notifications'] == true,
        batteryWhitelist: m['batteryWhitelist'] == true,
        media: m['media'] == true,
        sdk: (m['sdk'] as num?)?.toInt() ?? 0,
        manufacturer: m['manufacturer'] as String? ?? '',
      );
    } catch (e) {
      AppLog.instance.warn('后台生成', '权限状态检测失败：$e');
      return null;
    }
  }

  /// 主动申请 POST_NOTIFICATIONS（Android 13+ 运行时权限）。
  /// 首次开启后台生成/首次生成时调用；已授权直接返回 true。
  /// 用户拒绝后系统不再弹框，需经 [openNotificationSettings] 跳转开启。
  static Future<bool> requestNotificationPermission() async {
    try {
      final ok = await _channel
          .invokeMethod<bool>('requestNotificationPermission');
      AppLog.instance.info('后台生成', '通知权限申请结果=${ok ?? false}');
      return ok ?? false;
    } catch (e) {
      AppLog.instance.warn('后台生成', '通知权限申请失败：$e');
      return false;
    }
  }

  /// 一次请求齐全运行时权限：通知（Android 13+）+ 相册图片
  /// （13+ READ_MEDIA_IMAGES / 旧系统存储）。返回各权限授予状态。
  static Future<Map<String, bool>> requestStartupPermissions() async {
    try {
      final m = await _channel
          .invokeMapMethod<String, dynamic>('requestStartupPermissions');
      final out = <String, bool>{
        'notifications': m?['notifications'] == true,
        'media': m?['media'] == true,
      };
      AppLog.instance.info('权限', '启动权限申请结果=$out');
      return out;
    } catch (e) {
      AppLog.instance.warn('权限', '启动权限申请失败：$e');
      return {'notifications': false, 'media': false};
    }
  }

  static Future<void> openNotificationSettings() async {
    try {
      await _channel.invokeMethod<bool>('openNotificationSettings');
    } catch (_) {}
  }

  static Future<void> openBatterySettings() async {
    try {
      await _channel.invokeMethod<bool>('openBatterySettings');
    } catch (_) {}
  }

  static Future<void> openAutostartSettings() async {
    try {
      await _channel.invokeMethod<bool>('openAutostartSettings');
    } catch (_) {}
  }

  static Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod<bool>('openAppSettings');
    } catch (_) {}
  }
}
