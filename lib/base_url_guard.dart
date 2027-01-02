/// 自定义 Base URL 守卫（审计附录4 P1-1，纯逻辑可单测）。
///
/// 规则：
/// - 默认只允许 https；无 scheme 时补 https；
/// - http 仅限 localhost / 局域网 / .local，且标记 [BaseUrlCheck.needsInsecureConfirm]，
///   调用方必须二次确认并明示明文风险后才可保存/使用；
/// - 保存/使用前剥离 userinfo、query、fragment（凭据绝不落盘、不进日志）；
/// - 日志只记 host，见 [BaseUrlCheck.hostForLog]。
class BaseUrlCheck {
  /// 清洗后的 Base（无尾斜杠）；无效时为 null。
  final String? sanitized;

  /// host（小写）；解析不出时为空串。日志只许记这个。
  final String host;

  /// 是否为 http 明文（仅局域网/localhost 才会通过校验）。
  final bool isInsecureHttp;

  /// 无效原因（人话，可直接提示用户）；有效时为 null。
  final String? error;

  const BaseUrlCheck({
    this.sanitized,
    this.host = '',
    this.isInsecureHttp = false,
    this.error,
  });

  bool get ok => sanitized != null;

  /// http 局域网：保存前必须二次确认明文风险。
  bool get needsInsecureConfirm => ok && isInsecureHttp;

  String get hostForLog => host.isEmpty ? '(无效地址)' : host;
}

/// host 是否为本机/局域网（http 明文的唯一放行范围）。
bool isLocalOrLanHost(String host) {
  final h = host.trim().toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
  if (h.isEmpty) return false;
  if (h == 'localhost' || h.endsWith('.local') || h == '::1') return true;
  final parts = h.split('.');
  if (parts.length != 4) return false;
  final nums = parts.map(int.tryParse).toList();
  if (nums.any((n) => n == null || n < 0 || n > 255)) return false;
  final a = nums[0]!, b = nums[1]!;
  if (a == 127 || a == 10) return true; // loopback / 10.0.0.0/8
  if (a == 192 && b == 168) return true; // 192.168.0.0/16
  if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12
  if (a == 169 && b == 254) return true; // link-local
  return false;
}

/// 校验并清洗自定义 Base。[raw] 为空返回 error='empty' 的无效结果，
/// 调用方按「未设置」处理即可（不要把空当非法地址报错给用户时自查）。
BaseUrlCheck checkBaseUrl(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return const BaseUrlCheck(error: 'empty');
  if (!s.contains('://')) s = 'https://$s';
  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) {
    return const BaseUrlCheck(error: '地址无效，请填 https:// 开头的完整地址');
  }
  final host = uri.host.toLowerCase();
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    return BaseUrlCheck(host: host, error: '只支持 https:// 地址（局域网调试可用 http://）');
  }
  if (scheme == 'http' && !isLocalOrLanHost(host)) {
    return BaseUrlCheck(
      host: host,
      error: 'http 明文只允许 localhost/局域网地址，公网地址必须用 https://，'
          '否则 Token/API Key 会明文发出',
    );
  }
  // 剥 userinfo/query/fragment，只留 scheme://host[:port][/path]。
  final path = uri.path.replaceAll(RegExp(r'/+$'), '');
  final port = uri.hasPort ? ':${uri.port}' : '';
  final hostPart = host.contains(':') ? '[$host]' : host; // IPv6
  return BaseUrlCheck(
    sanitized: '$scheme://$hostPart$port$path',
    host: host,
    isInsecureHttp: scheme == 'http',
  );
}

/// 清洗已存量/待保存的 Base：有效返回清洗值，无效返回空串
/// （调用方回落默认/官方）。http 局域网保留（保存时已二次确认过）。
String sanitizeBaseUrlOrEmpty(String raw) => checkBaseUrl(raw).sanitized ?? '';
