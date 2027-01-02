/// 日志结构化脱敏（审计附录4 P1-2，纯逻辑可单测）。
///
/// 日志可一键复制/导出/分享，掩码是唯一防线。覆盖：
/// Bearer 头、api_key/token/password 等键值（= 或 :，含引号与短值）、
/// URL userinfo 与 query 里的敏感参数、sk- 前缀密钥、点分 JWT、
/// 以及原有的长串（≥24 位）兜底。只留尾 4 位便于对账。
String maskSecrets(String s) {
  var out = s;

  String tail(String v) =>
      v.length <= 4 ? '••••' : '••••${v.substring(v.length - 4)}';

  // 1) URL userinfo：scheme://user:pass@host → scheme://••••@host
  out = out.replaceAllMapped(
    RegExp(r'([A-Za-z][A-Za-z0-9+.-]*://)[^/\s@]+@'),
    (m) => '${m.group(1)}••••@',
  );

  // 2) Bearer <token>（任意长度，含点分 JWT）
  out = out.replaceAllMapped(
    RegExp(r'\b(Bearer)\s+([A-Za-z0-9._\-+/=]{4,})', caseSensitive: false),
    (m) => '${m.group(1)} ${tail(m.group(2)!)}',
  );

  // 3) 敏感键值：api_key= / token: / password="..." 等，短值也掩。
  //    值取到空白/&/;/,/引号/括号为止；保留键名与分隔符。
  out = out.replaceAllMapped(
    RegExp(
      r'''\b(api[_-]?key|access[_-]?token|refresh[_-]?token|auth[_-]?token|token|password|passwd|secret|authorization|cookie)\b("?\s*[:=]\s*)("?)([^\s&;,"'\)\]}]{1,})''',
      caseSensitive: false,
    ),
    (m) => m.group(4)!.toLowerCase() == 'bearer'
        ? m.group(0)! // Authorization: Bearer … 已由上一步掩 token 本体
        : '${m.group(1)}${m.group(2)}${m.group(3)}${tail(m.group(4)!)}',
  );

  // 4) sk- 前缀密钥（含 sk-proj- 分段）
  out = out.replaceAllMapped(
    RegExp(r'\bsk-[A-Za-z0-9_\-]{8,}'),
    (m) => 'sk-${tail(m.group(0)!)}',
  );

  // 5) 点分 JWT / 三段长串：aaa.bbb.ccc，每段 ≥8 位
  out = out.replaceAllMapped(
    RegExp(r'\b[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b'),
    (m) => tail(m.group(0)!),
  );

  // 6) 兜底：≥24 位连续密钥串只留尾 4 位（原有行为）
  out = out.replaceAllMapped(
    RegExp(r'[A-Za-z0-9_\-]{24,}'),
    (m) => tail(m.group(0)!),
  );

  return out;
}
