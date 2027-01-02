/// 多角色分栏数据：每角色独立正面/负面/位置/启停。
/// 纯逻辑，可单测；UI 控制器在 main.dart。
class CharSlotData {
  String name; // 角色名（可改名，空=显示「角色N」；只作 UI 标识不发送）
  String prompt;
  String uc;
  double x;
  double y;
  bool enabled;
  CharSlotData({
    this.name = '',
    this.prompt = '',
    this.uc = '',
    this.x = 0.5,
    this.y = 0.5,
    this.enabled = true,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'prompt': prompt,
        'uc': uc,
        'x': x,
        'y': y,
        'enabled': enabled,
      };

  factory CharSlotData.fromJson(Map<dynamic, dynamic> j) => CharSlotData(
        name: j['name'] is String ? j['name'] as String : '',
        prompt: j['prompt'] is String ? j['prompt'] as String : '',
        uc: j['uc'] is String ? j['uc'] as String : '',
        x: ((j['x'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
        y: ((j['y'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
        enabled: j['enabled'] != false,
      );

  CharSlotData copy() => CharSlotData(
      name: name, prompt: prompt, uc: uc, x: x, y: y, enabled: enabled);

  /// UI 展示名：有名字用名字，否则「角色N」（index 从 0 起）。
  String displayName(int index) =>
      name.trim().isEmpty ? '角色${index + 1}' : name.trim();
}

/// 旧版单角色文本迁移为一个分栏（空文本也保留一个空栏）。
List<CharSlotData> migrateLegacyChar(String? legacy) =>
    [CharSlotData(prompt: legacy ?? '')];

List<CharSlotData> decodeCharacters(dynamic raw, String? legacy) {
  if (raw is List) {
    // 空列表是用户删光角色后的合法状态，不复活空栏。
    return raw.whereType<Map>().map(CharSlotData.fromJson).toList();
  }
  return migrateLegacyChar(legacy);
}

/// 启用且正面非空的角色（真正发给 API 的）。
List<CharSlotData> activeCharacters(List<CharSlotData> all) =>
    all.where((c) => c.enabled && c.prompt.trim().isNotEmpty).toList();

String _withPrefix(String text) {
  final t = text.trim();
  final lower = t.toLowerCase();
  for (final p in ['girl', 'boy', 'other', '1girl', '1boy', 'woman', 'man']) {
    if (lower == p || lower.startsWith('$p,') || lower.startsWith('$p ')) {
      return t;
    }
  }
  return 'girl, $t';
}

/// 正面 char_captions。
List<Map<String, dynamic>> charCaptions(List<CharSlotData> all,
        {bool autoPosition = false}) =>
    [
      for (final c in activeCharacters(all))
        {
          'char_caption': _withPrefix(c.prompt),
          'centers': [
            autoPosition ? {'x': 0.5, 'y': 0.5} : {'x': c.x, 'y': c.y}
          ],
        }
    ];

/// 负面 char_captions，与正面一一对应（无负面给空串占位）。
List<Map<String, dynamic>> charNegativeCaptions(List<CharSlotData> all,
        {bool autoPosition = false}) =>
    [
      for (final c in activeCharacters(all))
        {
          'char_caption': c.uc.trim(),
          'centers': [
            autoPosition ? {'x': 0.5, 'y': 0.5} : {'x': c.x, 'y': c.y}
          ],
        }
    ];

bool useCharCoords(List<CharSlotData> all, {bool autoPosition = false}) {
  if (autoPosition) return false;
  final act = activeCharacters(all);
  return act.length > 1 || act.any((c) => c.x != 0.5 || c.y != 0.5);
}

/// 兼容旧字段：启用角色正面合并文本（预设/画廊详情展示）。
String joinedCharPrompt(List<CharSlotData> all) =>
    activeCharacters(all).map((c) => c.prompt.trim()).join(' | ');
