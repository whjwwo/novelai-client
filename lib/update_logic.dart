/// 更新下载校验纯逻辑（审计附录4 P1-11，可单测）。
///
/// 新 Release 强制 SHA-256 digest、下载 host 白名单、文件名 basename
/// 校验、下载大小上限。任一不合规直接拒绝，绝不「跳过校验继续装」。
library;

/// GitHub Release 附件的合法下载 host。
const Set<String> kUpdateDownloadHosts = {
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
};

/// APK 大小硬上限（防填盘）：当前包约 54MB，留足余量到 300MB。
const int kMaxApkBytes = 300 * 1024 * 1024;

/// digest 是否为可用的 `sha256:<64 位十六进制>`，返回期望哈希或 null。
String? expectedSha256(String? digest) {
  final d = digest?.trim().toLowerCase();
  if (d == null || !d.startsWith('sha256:')) return null;
  final hex = d.substring('sha256:'.length);
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(hex) ? hex : null;
}

/// 下载 URL 是否合规：https + host 白名单 + 路径以 .apk 结尾。
bool isAllowedApkUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (!kUpdateDownloadHosts.contains(uri.host.toLowerCase())) return false;
  if (uri.userInfo.isNotEmpty) return false;
  return uri.path.toLowerCase().endsWith('.apk');
}

/// 附件文件名是否安全：纯 basename、.apk 结尾、无路径穿越/分隔符。
bool isSafeApkName(String name) {
  final n = name.trim();
  if (n.isEmpty || n.length > 128) return false;
  if (n.contains('/') || n.contains('\\') || n.contains('..')) return false;
  if (n.startsWith('.')) return false;
  return n.toLowerCase().endsWith('.apk');
}

/// 下载大小上限：已知 apkSize 时以它为准（超 1 字节即异常），
/// 未知时用硬上限。返回允许的最大字节数。
int downloadByteCap(int apkSize) =>
    (apkSize > 0 && apkSize <= kMaxApkBytes) ? apkSize : kMaxApkBytes;

/// apkSize 本身是否可信（>0 且不超硬上限）。
bool isPlausibleApkSize(int apkSize) =>
    apkSize > 0 && apkSize <= kMaxApkBytes;
