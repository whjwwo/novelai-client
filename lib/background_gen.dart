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
/// 前台服务持有句柄（审计 P1-8）：start 返回自己的句柄，
/// stop 只还自己的引用；没 start 成功（句柄为 null）或拿别人的
/// 句柄 stop 都不影响其他持有者的保活。
class BackgroundGenHandle {
  final int id;
  const BackgroundGenHandle(this.id);
}

class BackgroundGen {
  BackgroundGen._();

  static const _channel = MethodChannel('novelai_client/background');

  static bool _running = false;
  static bool get running => _running;

  /// 持有者集合：生成与超分可重叠，先结束的一方不能停掉另一方的保活。
  static final Set<int> _holders = {};
  static int _nextId = 0;
  static Future<bool>? _starting;

  static DateTime? _lastUpdate;

  /// 启动前台服务（常驻进度通知）。成功返回本轮句柄，失败返回 null
  /// （只清自己的引用，绝不清掉其他持有者）；失败只记日志，生成照常。
  static Future<BackgroundGenHandle?> start(String title, String text) async {
    final handle = BackgroundGenHandle(++_nextId);
    _holders.add(handle.id);
    if (_running) {
      update(title, text);
      return handle;
    }
    // 并发 start 合并为一次原生启动，避免两轮各发一次互相覆盖。
    final starting = _starting;
    if (starting != null) {
      final ok = await starting;
      if (ok && _running) {
        update(title, text);
        return handle;
      }
      _holders.remove(handle.id);
      return null;
    }
    final fut = _startNative(title, text);
    _starting = fut;
    final ok = await fut;
    if (identical(_starting, fut)) _starting = null;
    if (!ok) {
      _holders.remove(handle.id);
      return null;
    }
    return handle;
  }

  static Future<bool> _startNative(String title, String text) async {
    try {
      final ok = await _channel.invokeMethod<bool>('startService', {
        'title': title,
        'text': text,
        'progress': -1,
      }).timeout(const Duration(seconds: 5));
      _running = ok ?? false;
      _lastUpdate = DateTime.now();
      AppLog.instance.info('后台生成', '前台服务启动=$_running $title');
      return _running;
    } catch (e) {
      AppLog.instance.warn('后台生成', '前台服务启动失败（生成继续，无保活）：$e');
      // 超时时原生侧可能已启动：仅当没有其他持有者时补停防残留，
      // 有他人在用绝不能误停（审计 P1-8）。
      if (_holders.length <= 1) {
        _running = false;
        try {
          await _channel
              .invokeMethod<bool>('stopService')
              .timeout(const Duration(seconds: 3));
        } catch (e) {
          AppLog.instance
              .warn('后台生成', '补停前台服务失败：${e.runtimeType}');
        }
      }
      return false;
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
        .then((_) {}, onError: (Object e) {
          AppLog.instance.warn('后台生成', '进度通知更新失败：${e.runtimeType}');
        });
  }

  /// 归还本轮句柄（生成结束/取消/失败都调）；句柄为 null（本轮没
  /// start 成功，如后台生成开关关）或句柄不属于持有者时直接返回，
  /// 绝不递减他人的引用。最后一个持有者归还才停服务。
  static Future<void> stop([BackgroundGenHandle? handle]) async {
    if (handle == null) return;
    if (!_holders.remove(handle.id)) return;
    if (_holders.isNotEmpty || !_running) return;
    _running = false;
    try {
      await _channel
          .invokeMethod<bool>('stopService')
          .timeout(const Duration(seconds: 5));
      AppLog.instance.info('后台生成', '前台服务已停止');
    } catch (e) {
      AppLog.instance.warn('后台生成', '停止前台服务失败：${e.runtimeType}');
    }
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

  /// 申请相册（读图）权限：只在用户点设置页相册行时调用（审计 P1-10，
  /// 启动不索权；选图走系统选择器本就免权限，此权限供保存/导入补开）。
  static Future<bool> requestMediaPermission() async {
    try {
      final m = await _channel
          .invokeMapMethod<String, dynamic>('requestMediaPermission');
      final ok = m?['media'] == true;
      AppLog.instance.info('权限', '相册权限申请结果=$ok');
      return ok;
    } catch (e) {
      AppLog.instance.warn('权限', '相册权限申请失败：$e');
      return false;
    }
  }

  static Future<void> openNotificationSettings() async {
    try {
      await _channel.invokeMethod<bool>('openNotificationSettings');
    } catch (e) {
      AppLog.instance.warn('后台生成', '打开通知设置失败：${e.runtimeType}');
    }
  }

  static Future<void> openBatterySettings() async {
    try {
      await _channel.invokeMethod<bool>('openBatterySettings');
    } catch (e) {
      AppLog.instance.warn('后台生成', '打开电池设置失败：${e.runtimeType}');
    }
  }

  static Future<void> openAutostartSettings() async {
    try {
      await _channel.invokeMethod<bool>('openAutostartSettings');
    } catch (e) {
      AppLog.instance.warn('后台生成', '打开自启动设置失败：${e.runtimeType}');
    }
  }

  static Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod<bool>('openAppSettings');
    } catch (e) {
      AppLog.instance.warn('后台生成', '打开应用设置失败：${e.runtimeType}');
    }
  }
}
