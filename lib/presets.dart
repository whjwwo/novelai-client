import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'app_log.dart';
import 'characters.dart';
import 'codex.dart';
import 'json_file_store.dart';

import 'theme.dart';

// 浅色苹果风配色，与 main.dart 一致；文件内自备，避免循环 import main.dart。
Color get _kBlue => AppColors.blue; // getter：随深浅色板切换，不快照
Color get _kInk => AppColors.ink; // getter：随深浅色板切换，不快照
Color get _kGray => AppColors.ink2; // getter：随深浅色板切换，不快照
Color get _kCard => AppColors.fillSolid; // getter：随深浅色板切换，不快照
/// 应用时不覆盖当前对应设置）。
class PromptPreset {
  final String id;
  final String name;
  final String category;
  final String prompt;
  final String uc;
  // 旧版单角色文本：仅作兼容/展示。characters 非空时由其派生，
  // 应用预设优先用 characters 数组，绝不把「角色1 | 角色2」拼成一栏。
  final String charPrompt;
  // 多角色分栏全量（名/正面/负面/位置/启停，含停用与空栏），不瘦身。
  final List<CharSlotData> characters;
  final String? ucPreset; // 官方负面 UC 预设档
  final bool? charAutoPosition; // 位置由 AI 决定
  final String? model;
  final int? width;
  final int? height;
  final int? steps;
  final double? cfg;
  final String? sampler;
  final String? quality;
  final DateTime createdAt;

  PromptPreset({
    required this.id,
    required this.name,
    this.category = '',
    required this.prompt,
    this.uc = '',
    String charPrompt = '',
    List<CharSlotData> characters = const [],
    this.ucPreset,
    this.charAutoPosition,
    this.model,
    this.width,
    this.height,
    this.steps,
    this.cfg,
    this.sampler,
    this.quality,
    DateTime? createdAt,
  })  : characters = characters.map((c) => c.copy()).toList(),
        charPrompt =
            characters.isNotEmpty ? joinedCharPrompt(characters) : charPrompt,
        createdAt = createdAt ?? DateTime.now();

  bool get hasParams =>
      ucPreset != null ||
      charAutoPosition != null ||
      model != null ||
      width != null ||
      height != null ||
      steps != null ||
      cfg != null ||
      sampler != null ||
      quality != null;

  /// 非空参数组成的 Map，键名与 [PromptPreset.fromCurrent] 的 params 一致。
  Map<String, dynamic> paramsMap() => <String, dynamic>{
        if (model != null) 'model': model,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (steps != null) 'steps': steps,
        if (cfg != null) 'cfg': cfg,
        if (sampler != null) 'sampler': sampler,
        if (quality != null) 'quality': quality,
        if (ucPreset != null) 'ucPreset': ucPreset,
        if (charAutoPosition != null) 'charAutoPosition': charAutoPosition,
      };

  PromptPreset copyWith({
    String? name,
    String? category,
    String? prompt,
    String? uc,
    String? charPrompt,
    List<CharSlotData>? characters,
    String? ucPreset,
    bool? charAutoPosition,
    String? model,
    int? width,
    int? height,
    int? steps,
    double? cfg,
    String? sampler,
    String? quality,
  }) {
    return PromptPreset(
      id: id,
      name: name ?? this.name,
      category: category ?? this.category,
      prompt: prompt ?? this.prompt,
      uc: uc ?? this.uc,
      charPrompt: charPrompt ?? this.charPrompt,
      // 编辑页改了角色文本（与派生值不同）时旧分栏作废，避免应用时
      // 仍用旧 characters 覆盖用户刚改的文本；未改则全量保留。
      characters: characters ??
          (charPrompt != null && charPrompt != this.charPrompt
              ? const <CharSlotData>[]
              : this.characters),
      ucPreset: ucPreset ?? this.ucPreset,
      charAutoPosition: charAutoPosition ?? this.charAutoPosition,
      model: model ?? this.model,
      width: width ?? this.width,
      height: height ?? this.height,
      steps: steps ?? this.steps,
      cfg: cfg ?? this.cfg,
      sampler: sampler ?? this.sampler,
      quality: quality ?? this.quality,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'category': category,
        'prompt': prompt,
        'uc': uc,
        'charPrompt': charPrompt,
        if (characters.isNotEmpty)
          'characters': characters.map((c) => c.toJson()).toList(),
        ...paramsMap(),
        'createdAt': createdAt.millisecondsSinceEpoch,
      };

  /// 容错解析：字段别名 name/title、category/group、
  /// prompt/positive/positivePrompt、uc/negativePrompt/negative、
  /// charPrompt/character、cfg/scale、quality/qualityTags；
  /// 参数可平铺在顶层，也可嵌在 params Map 里；
  /// 数字字段接受 num 或数字字符串；createdAt 接受毫秒数或 ISO 字符串。
  factory PromptPreset.fromJson(Map<String, dynamic> json) {
    final rawParams = json['params'];
    final params = rawParams is Map
        ? rawParams.map((k, v) => MapEntry('$k', v))
        : const <String, dynamic>{};

    dynamic pick(List<String> keys) {
      for (final k in keys) {
        if (json[k] != null) return json[k];
      }
      for (final k in keys) {
        if (params[k] != null) return params[k];
      }
      return null;
    }

    final name = _s(pick(const ['name', 'title']));
    final prompt = _s(pick(const ['prompt', 'positive', 'positivePrompt']));
    var id = _s(json['id']);
    if (id.isEmpty) id = 'preset_${_stableHash('$name\n$prompt')}';
    return PromptPreset(
      id: id,
      name: name,
      category: _s(pick(const ['category', 'group'])),
      prompt: prompt,
      uc: _s(pick(const ['uc', 'negativePrompt', 'negative'])),
      charPrompt: _s(pick(const ['charPrompt', 'character', 'characterPrompt'])),
      // 新格式 characters 数组优先；旧文件只有 charPrompt 时留空，
      // 应用时走 migrateLegacyChar 单栏迁移，兼容不丢。
      characters: pick(const ['characters']) is List
          ? decodeCharacters(pick(const ['characters']), null)
          : const <CharSlotData>[],
      ucPreset: _sn(pick(const ['ucPreset', 'genUcPreset', 'negativePreset'])),
      charAutoPosition: _b(pick(const ['charAutoPosition'])),
      model: _sn(pick(const ['model'])),
      width: _i(pick(const ['width'])),
      height: _i(pick(const ['height'])),
      steps: _i(pick(const ['steps'])),
      cfg: _d(pick(const ['cfg', 'scale'])),
      sampler: _sn(pick(const ['sampler'])),
      quality: _sn(pick(const ['quality', 'qualityTags'])),
      createdAt: _parseDate(pick(const ['createdAt', 'created_at'])),
    );
  }

  /// 由当前编辑状态构造预设。[params] 键名：model/width/height/steps/
  /// cfg（或 scale）/sampler/quality（或 qualityTags），值类型容错。
  /// [includeParams] 为 false 时不带任何参数。
  factory PromptPreset.fromCurrent({
    required String name,
    String category = '',
    required String prompt,
    String uc = '',
    String charPrompt = '',
    List<CharSlotData> characters = const [],
    Map<String, dynamic> params = const <String, dynamic>{},
    bool includeParams = true,
  }) {
    final p = includeParams ? params : const <String, dynamic>{};
    return PromptPreset(
      id: 'preset_${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      category: category,
      prompt: prompt,
      uc: uc,
      charPrompt: charPrompt,
      characters: characters,
      ucPreset: _sn(p['ucPreset'] ?? p['genUcPreset']),
      charAutoPosition: _b(p['charAutoPosition']),
      model: _sn(p['model']),
      width: _i(p['width']),
      height: _i(p['height']),
      steps: _i(p['steps']),
      cfg: _d(p['cfg'] ?? p['scale']),
      sampler: _sn(p['sampler']),
      quality: _sn(p['quality'] ?? p['qualityTags']),
    );
  }
}

/// 应用预设前参数校验（审计附录3 P1-10）：按 app_settings 同口径
/// clamp/白名单，导入的 steps=999、width=99999、cfg=-5、sampler
/// 乱填不再原样进本会话发送。返回 (修正后预设, 修正说明列表)；
/// 不合规的枚举字段丢弃（保留当前值），数值 clamp 到范围内。
/// [modelIds] 给定时模型不在清单内也丢弃。
(PromptPreset, List<String>) sanitizePresetParams(PromptPreset preset,
    {List<String>? modelIds}) {
  final notes = <String>[];
  int? clampInt(String label, int? v, int lo, int hi) {
    if (v == null) return null;
    final c = v.clamp(lo, hi).toInt();
    if (c != v) notes.add('$label $v→$c');
    return c;
  }

  String? whitelist(String label, String? v, List<String> allowed) {
    if (v == null) return null;
    if (allowed.contains(v)) return v;
    notes.add('$label「$v」不认识，已保留当前值');
    return null;
  }

  final cfg = preset.cfg == null
      ? null
      : preset.cfg!.clamp(1, 10).toDouble();
  if (cfg != null && cfg != preset.cfg) {
    notes.add('CFG ${preset.cfg}→$cfg');
  }
  final sanitized = PromptPreset(
    id: preset.id,
    name: preset.name,
    category: preset.category,
    prompt: preset.prompt,
    uc: preset.uc,
    charPrompt: preset.charPrompt,
    characters: preset.characters,
    ucPreset: whitelist('负面预设', preset.ucPreset,
        const ['none', 'heavy', 'light', 'human', 'furry']),
    charAutoPosition: preset.charAutoPosition,
    model: modelIds == null
        ? preset.model
        : whitelist('模型', preset.model, modelIds),
    width: clampInt('宽度', preset.width, 64, 4096),
    height: clampInt('高度', preset.height, 64, 4096),
    steps: clampInt('步数', preset.steps, 1, 50),
    cfg: cfg,
    sampler: whitelist('采样器', preset.sampler,
        const ['k_euler_ancestral', 'k_dpmpp_2m', 'k_euler']),
    quality:
        whitelist('质量预设', preset.quality, const ['off', 'light', 'standard']),
    createdAt: preset.createdAt,
  );
  return (sanitized, notes);
}

/// 应用预设将覆盖当前哪些内容（P1-10）：正面/负面/角色栏/参数
/// 任一不同且当前有内容（参数只要不同）就列出，供确认框明示，
/// 不再只比对正面、静默覆盖负面与角色栏。
List<String> presetApplyDiffs(
  PromptPreset preset, {
  required String currentPrompt,
  required String currentUc,
  required String currentChar,
  required List<CharSlotData> currentCharacters,
  required Map<String, dynamic> currentParams,
}) {
  final diffs = <String>[];
  if (currentPrompt.trim().isNotEmpty &&
      currentPrompt.trim() != preset.prompt.trim()) {
    diffs.add('正面提示词');
  }
  if (currentUc.trim().isNotEmpty && currentUc.trim() != preset.uc.trim()) {
    diffs.add('负面提示词');
  }
  final currentCharText = currentCharacters.isNotEmpty
      ? currentCharacters
          .map((c) => '${c.name}|${c.prompt}|${c.uc}|${c.enabled}')
          .join('\n')
      : currentChar.trim();
  final presetCharText = preset.characters.isNotEmpty
      ? preset.characters
          .map((c) => '${c.name}|${c.prompt}|${c.uc}|${c.enabled}')
          .join('\n')
      : preset.charPrompt.trim();
  final currentHasChar = currentCharacters.any(
          (c) => c.prompt.trim().isNotEmpty || c.uc.trim().isNotEmpty) ||
      currentChar.trim().isNotEmpty;
  if (currentHasChar && currentCharText != presetCharText) {
    diffs.add('角色栏');
  }
  final params = preset.paramsMap();
  final paramDiff = params.entries.any((e) =>
      currentParams.containsKey(e.key) && currentParams[e.key] != e.value);
  if (paramDiff) diffs.add('生成参数');
  return diffs;
}

/// 预设持久化：文档目录 presets.json（JSON 数组）。
/// 走共用 JsonFileStore（P1-6）：串行+tmp+rename 原子写，
/// 损坏留档并回退 bak，不再「损坏回空、下次保存覆盖全部」。
class PresetStore {
  PresetStore._();
  static final PresetStore instance = PresetStore._();

  late final JsonFileStore _store = JsonFileStore.provider(() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/presets.json');
  });

  /// 最近一次加载是否遇到损坏（已留档/回退），供页面提示。
  bool lastLoadCorrupt = false;

  Future<List<PromptPreset>> load() async {
    final result = await _store.read();
    lastLoadCorrupt = result.corrupt;
    if (result.corrupt) {
      // 审计 P1-9：损坏不静默，warn 留面包屑（原文件已由 JsonFileStore 留档）
      AppLog.instance.warn('预设',
          '预设文件损坏，${result.recoveredFromBackup ? '已从备份恢复' : '无可用备份按空处理'}');
    }
    if (result.data == null) return <PromptPreset>[];
    return parseList(result.data);
  }

  Future<void> save(List<PromptPreset> presets) async {
    await _store.write(presets.map((p) => p.toJson()).toList(), indent: true);
  }

  /// 容错解析预设列表：顶层 List、Map 含 presets/items/data/list 之一，
  /// 或单个预设 Map。名称与提示词都为空的条目跳过。
  static List<PromptPreset> parseList(dynamic root) {
    final out = <PromptPreset>[];
    void addItem(dynamic item) {
      if (item is Map) {
        final p =
            PromptPreset.fromJson(item.map((k, v) => MapEntry('$k', v)));
        if (p.name.isNotEmpty || p.prompt.isNotEmpty) out.add(p);
      }
    }

    if (root is List) {
      root.forEach(addItem);
    } else if (root is Map) {
      var found = false;
      for (final key in const ['presets', 'items', 'data', 'list']) {
        final v = root[key];
        if (v is List) {
          found = true;
          v.forEach(addItem);
        }
      }
      if (!found) addItem(root);
    }
    return out;
  }
}

/// 预设页：搜索、分类筛选、保存当前、应用/编辑/删除、导入/导出 JSON，
/// 搜索时同时展示法典词条命中（带「法典」标）。
/// 点按应用后回调 [onApply] 并自动返回上一页。
class PresetsPage extends StatefulWidget {
  final String currentPrompt;
  final String currentUc;
  final String currentChar;
  // 当前多角色分栏全量：保存预设时整组存入，不拼成单栏文本。
  final List<CharSlotData> currentCharacters;

  /// 当前生成参数，键名见 [PromptPreset.fromCurrent]。
  final Map<String, dynamic> currentParams;
  final void Function(PromptPreset preset) onApply;

  /// 可选法典词条（通常传 CodexManager.instance.entries）。
  final List<CodexEntry> codexEntries;

  const PresetsPage({
    super.key,
    this.currentPrompt = '',
    this.currentUc = '',
    this.currentChar = '',
    this.currentCharacters = const <CharSlotData>[],
    this.currentParams = const <String, dynamic>{},
    required this.onApply,
    this.codexEntries = const <CodexEntry>[],
  });

  @override
  State<PresetsPage> createState() => _PresetsPageState();
}

class _PresetsPageState extends State<PresetsPage> {
  List<PromptPreset> _presets = <PromptPreset>[];
  bool _loading = true;
  String _query = '';
  String? _category;
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final list = await PresetStore.instance.load();
    if (!mounted) return;
    setState(() {
      _presets = list;
      _loading = false;
    });
  }

  Future<void> _persist() => PresetStore.instance.save(_presets);

  List<String> get _categories {
    final set = <String>{};
    for (final p in _presets) {
      if (p.category.trim().isNotEmpty) set.add(p.category.trim());
    }
    return set.toList()..sort();
  }

  bool _matchesPreset(PromptPreset p) {
    if (_category != null && p.category.trim() != _category) return false;
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return p.name.toLowerCase().contains(q) ||
        p.category.toLowerCase().contains(q) ||
        p.prompt.toLowerCase().contains(q) ||
        p.uc.toLowerCase().contains(q) ||
        p.charPrompt.toLowerCase().contains(q) ||
        p.characters.any((c) =>
            c.name.toLowerCase().contains(q) ||
            c.prompt.toLowerCase().contains(q) ||
            c.uc.toLowerCase().contains(q));
  }

  List<CodexEntry> get _codexHits {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return const <CodexEntry>[];
    final out = <CodexEntry>[];
    for (final e in widget.codexEntries) {
      if (_category != null && e.category.trim() != _category) continue;
      if (e.title.toLowerCase().contains(q) ||
          e.category.toLowerCase().contains(q) ||
          e.prompt.toLowerCase().contains(q)) {
        out.add(e);
        if (out.length >= 50) break;
      }
    }
    return out;
  }

  void _snack(String msg) {
    if (!mounted) return;
    showTopToast(context, msg);
  }

  void _snackError(String msg) {
    if (!mounted) return;
    showErrorToast(context, msg);
  }

  /// 对话框关闭动画期间控制器仍被引用，延迟释放避免 used-after-dispose。
  void _disposeLater(List<TextEditingController> ctrls) {
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      for (final c in ctrls) {
        c.dispose();
      }
    });
  }

  Future<bool> _confirm(String title, String content, String confirmLabel) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.float)),
        title: Text(title,
            style: TextStyle(
                color: _kInk, fontSize: 18, fontWeight: FontWeight.w700)),
        content: Text(content,
            style: TextStyle(color: _kGray, fontSize: 15, height: 1.45)),
        actions: _actions(ctx, confirmLabel),
      ),
    );
    return ok ?? false;
  }

  List<Widget> _actions(BuildContext ctx, String confirmLabel) => <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text('取消', style: TextStyle(color: _kGray)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: _kBlue,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmLabel),
        ),
      ];

  Widget _field(TextEditingController ctrl, String label,
      {String? hint, int maxLines = 1}) {
    return TextField(
      controller: ctrl,
      maxLines: maxLines,
      minLines: maxLines > 1 ? 2 : 1,
      style: TextStyle(color: _kInk, fontSize: 15),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: TextStyle(color: _kGray),
        hintStyle: TextStyle(color: _kGray),
        filled: true,
        fillColor: _kCard,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: _kBlue, width: 1.5)),
      ),
    );
  }

  Future<void> _apply(PromptPreset preset) async {
    // 确认扩到负面/角色栏/参数（P1-10），文案列明覆盖范围。
    final diffs = presetApplyDiffs(
      preset,
      currentPrompt: widget.currentPrompt,
      currentUc: widget.currentUc,
      currentChar: widget.currentChar,
      currentCharacters: widget.currentCharacters,
      currentParams: widget.currentParams,
    );
    if (diffs.isNotEmpty) {
      final ok = await _confirm(
        '覆盖当前内容？',
        '应用「${preset.name}」将替换当前${diffs.join('、')}。',
        '覆盖并应用',
      );
      if (!ok || !mounted) return;
    }
    widget.onApply(preset);
    if (mounted) Navigator.of(context).maybePop();
  }

  void _applyCodex(CodexEntry e) {
    _apply(PromptPreset(
      id: e.id,
      name: e.title,
      category: e.category,
      prompt: e.prompt,
      uc: e.negativePrompt,
      charPrompt: e.charPrompt,
    ));
  }

  Future<void> _saveCurrent() async {
    final nameCtrl = TextEditingController();
    final catCtrl = TextEditingController(text: _category ?? '');
    var includeParams = widget.currentParams.isNotEmpty;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.float)),
          title: Text('保存当前为预设',
              style: TextStyle(
                  color: _kInk, fontSize: 18, fontWeight: FontWeight.w700)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.currentPrompt.trim().isNotEmpty) ...[
                Text(widget.currentPrompt.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: _kGray, fontSize: 13, height: 1.4)),
                const SizedBox(height: 14),
              ],
              _field(nameCtrl, '预设名称', hint: '例如：冷玉暖烛'),
              const SizedBox(height: 12),
              _field(catCtrl, '分类（可选）', hint: '例如：画风 / 角色 / 场景'),
              const SizedBox(height: 4),
              SettingSwitchRow(
                title: '包含生成参数',
                subtitle: widget.currentParams.isEmpty
                    ? '当前无参数可保存'
                    : '模型、尺寸、步数、CFG、采样器、质量标签',
                value: includeParams,
                onChanged: widget.currentParams.isEmpty
                    ? null
                    : (v) => setLocal(() => includeParams = v),
              ),
            ],
          ),
          actions: _actions(ctx, '保存'),
        ),
      ),
    );
    final name = nameCtrl.text.trim();
    final category = catCtrl.text.trim();
    _disposeLater([nameCtrl, catCtrl]);
    if (ok != true || !mounted) return;
    final preset = PromptPreset.fromCurrent(
      name: name.isEmpty ? '未命名预设' : name,
      category: category,
      prompt: widget.currentPrompt,
      uc: widget.currentUc,
      charPrompt: widget.currentChar,
      characters: widget.currentCharacters,
      params: widget.currentParams,
      includeParams: includeParams,
    );
    setState(() => _presets.insert(0, preset));
    await _persist();
    _snack('已保存预设「${preset.name}」');
  }

  Future<void> _edit(PromptPreset preset) async {
    final nameCtrl = TextEditingController(text: preset.name);
    final catCtrl = TextEditingController(text: preset.category);
    final promptCtrl = TextEditingController(text: preset.prompt);
    final ucCtrl = TextEditingController(text: preset.uc);
    final charCtrl = TextEditingController(text: preset.charPrompt);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.float)),
        title: Text('编辑预设',
            style: TextStyle(
                color: _kInk, fontSize: 18, fontWeight: FontWeight.w700)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(nameCtrl, '预设名称'),
              const SizedBox(height: 12),
              _field(catCtrl, '分类（可选）'),
              const SizedBox(height: 12),
              _field(promptCtrl, '正面提示词', maxLines: 5),
              const SizedBox(height: 12),
              _field(ucCtrl, '负面提示词（UC）', maxLines: 3),
              const SizedBox(height: 12),
              _field(charCtrl, '角色提示词', maxLines: 3),
            ],
          ),
        ),
        actions: _actions(ctx, '保存'),
      ),
    );
    final name = nameCtrl.text.trim();
    final category = catCtrl.text.trim();
    final prompt = promptCtrl.text;
    final uc = ucCtrl.text;
    final charPrompt = charCtrl.text;
    _disposeLater([nameCtrl, catCtrl, promptCtrl, ucCtrl, charCtrl]);
    if (ok != true || !mounted) return;
    final idx = _presets.indexWhere((p) => p.id == preset.id);
    if (idx < 0) return;
    setState(() {
      _presets[idx] = preset.copyWith(
        name: name.isEmpty ? preset.name : name,
        category: category,
        prompt: prompt,
        uc: uc,
        charPrompt: charPrompt,
      );
    });
    await _persist();
    _snack('已更新预设');
  }

  Future<void> _delete(PromptPreset preset) async {
    final ok =
        await _confirm('删除预设？', '「${preset.name}」将被删除。', '删除');
    if (!ok || !mounted) return;
    final idx = _presets.indexWhere((p) => p.id == preset.id);
    if (idx < 0) return;
    setState(() => _presets.removeAt(idx));
    await _persist();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已删除「${preset.name}」'),
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: '撤销',
          textColor: Colors.white,
          onPressed: () {
            final at = idx > _presets.length ? _presets.length : idx;
            setState(() => _presets.insert(at, preset));
            _persist();
          },
        ),
      ),
    );
  }

  Future<void> _export() async {
    if (_presets.isEmpty) {
      _snack('暂无预设可导出');
      return;
    }
    try {
      final json = const JsonEncoder.withIndent('  ')
          .convert(_presets.map((p) => p.toJson()).toList());
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/presets-export.json');
      await file.writeAsString(json);
      await Clipboard.setData(ClipboardData(text: json));
      await Share.shareXFiles(
        <XFile>[XFile(file.path)],
        text: 'NovelAI 提示词预设（${_presets.length} 条）',
      );
      _snack('已导出 ${_presets.length} 条预设，JSON 已复制到剪贴板');
    } catch (e) {
      _snackError('导出失败：$e，检查存储空间后重试');
    }
  }

  Future<void> _import() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: _kCard, borderRadius: BorderRadius.circular(2)),
            ),
            const SizedBox(height: 8),
            ListTile(
              leading: Icon(Icons.folder_open_outlined, color: _kBlue),
              title: Text('从 JSON 文件导入',
                  style: TextStyle(color: _kInk, fontSize: 16)),
              onTap: () => Navigator.of(ctx).pop('file'),
            ),
            ListTile(
              leading: Icon(Icons.content_paste_outlined, color: _kBlue),
              title: Text('粘贴 JSON 导入',
                  style: TextStyle(color: _kInk, fontSize: 16)),
              onTap: () => Navigator.of(ctx).pop('paste'),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'file') {
      await _importFromFile();
    } else {
      await _importFromPaste();
    }
  }

  Future<void> _importFromFile() async {
    try {
      final result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const <String>['json'],
      );
      final path = result?.path;
      if (path == null) return;
      await _mergeImport(await File(path).readAsString());
    } catch (e) {
      _snackError('导入失败：$e，确认文件是预设 JSON 后重试');
    }
  }

  Future<void> _importFromPaste() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.float)),
        title: Text('粘贴 JSON 导入',
            style: TextStyle(
                color: _kInk, fontSize: 18, fontWeight: FontWeight.w700)),
        content: _field(ctrl, '预设 JSON', hint: '粘贴导出的预设 JSON', maxLines: 8),
        actions: _actions(ctx, '导入'),
      ),
    );
    final text = ctrl.text;
    _disposeLater([ctrl]);
    if (ok != true || text.trim().isEmpty) return;
    await _mergeImport(text);
  }

  /// 合并导入：按 id 或名称与现有（及本批已导入）去重。
  Future<void> _mergeImport(String text) async {
    final List<PromptPreset> incoming;
    try {
      incoming = PresetStore.parseList(jsonDecode(text));
    } catch (e) {
      AppLog.instance.warn('预设', '导入 JSON 解析失败：${e.runtimeType}');
      _snackError('导入失败：JSON 格式不正确，换一份预设文件再试');
      return;
    }
    if (incoming.isEmpty) {
      _snack('未解析到预设条目');
      return;
    }
    final ids = _presets.map((p) => p.id).toSet();
    final names = _presets.map((p) => p.name).toSet();
    final merged = List<PromptPreset>.of(_presets);
    var added = 0;
    var skipped = 0;
    for (final p in incoming) {
      if (ids.contains(p.id) || names.contains(p.name)) {
        skipped++;
        continue;
      }
      ids.add(p.id);
      names.add(p.name);
      merged.add(p);
      added++;
    }
    if (added > 0) {
      if (!mounted) return;
      setState(() => _presets = merged);
      await _persist();
    }
    _snack('导入 $added 条预设${skipped > 0 ? '，跳过 $skipped 条重复' : ''}');
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? _kBlue : AppColors.cardSolid,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: Text(label,
              style: TextStyle(
                  color: selected ? Colors.white : _kInk,
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
        ),
      ),
    );
  }

  Widget _badge(String text, {required bool filled}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: filled ? _kBlue.withValues(alpha: 0.12) : _kCard,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(text,
          style: TextStyle(
              color: filled ? _kBlue : _kGray,
              fontSize: 12,
              fontWeight: FontWeight.w600)),
    );
  }

  Widget _presetCard(PromptPreset p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Material(
        color: AppColors.cardSolid,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.xl),
          onTap: () => _apply(p),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: _kInk,
                              fontSize: 16,
                              fontWeight: FontWeight.w600)),
                      if (p.category.isNotEmpty || p.hasParams) ...[
                        const SizedBox(height: 6),
                        Wrap(spacing: 6, runSpacing: 4, children: [
                          if (p.category.isNotEmpty)
                            _badge(p.category, filled: false),
                          if (p.hasParams) _badge('含参数', filled: true),
                        ]),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        p.prompt.isEmpty ? '（无正面提示词）' : p.prompt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: _kGray, fontSize: 13, height: 1.4),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '编辑',
                  icon: Icon(Icons.edit_outlined, color: _kGray, size: 20),
                  onPressed: () => _edit(p),
                ),
                IconButton(
                  tooltip: '删除',
                  icon:
                      Icon(Icons.delete_outline, color: _kGray, size: 20),
                  onPressed: () => _delete(p),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _codexCard(CodexEntry e) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Material(
        color: AppColors.cardSolid,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.xl),
          onTap: () => _applyCodex(e),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: _kInk,
                              fontSize: 16,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 4, children: [
                        _badge('法典', filled: true),
                        if (e.category.isNotEmpty)
                          _badge(e.category, filled: false),
                      ]),
                      const SizedBox(height: 6),
                      Text(e.prompt,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: _kGray, fontSize: 13, height: 1.4)),
                    ],
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(Icons.chevron_right, color: _kGray, size: 20),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildList(List<PromptPreset> filtered, List<CodexEntry> codexHits) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: _kBlue));
    }
    if (filtered.isEmpty && codexHits.isEmpty) {
      final searching = _query.trim().isNotEmpty || _category != null;
      return AppEmptyState(
        icon: searching
            ? Icons.search_off_outlined
            : Icons.bookmark_border_outlined,
        title: searching ? '没有匹配的预设' : '暂无预设',
        message: searching ? '换个关键词再搜搜。' : '点右上角 + 保存当前提示词。',
      );
    }
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      children: [
        for (final p in filtered) _presetCard(p),
        if (codexHits.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Row(
              children: [
                Text('法典词条',
                    style: TextStyle(
                        color: _kInk,
                        fontSize: 16,
                        fontWeight: FontWeight.w700)),
                SizedBox(width: 8),
                Text('${codexHits.length} 条',
                    style: TextStyle(color: _kGray, fontSize: 13)),
              ],
            ),
          ),
          for (final e in codexHits) _codexCard(e),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final categories = _categories;
    // 选中分类可能因编辑/删除消失，回退到「全部」。
    if (_category != null && !categories.contains(_category)) {
      _category = null;
    }
    final filtered = _presets.where(_matchesPreset).toList();
    final codexHits = _codexHits;
    return Scaffold(
      backgroundColor: _kCard,
      appBar: AppBar(
        backgroundColor: _kCard,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: IconThemeData(color: _kBlue),
        title: Text('提示词预设',
            style: TextStyle(
                color: _kInk, fontSize: 20, fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: '保存当前为预设',
            icon: Icon(Icons.add_circle_outline, color: _kBlue),
            onPressed: _saveCurrent,
          ),
          PopupMenuButton<String>(
            tooltip: '导入 / 导出',
            icon: Icon(Icons.more_horiz, color: _kBlue),
            color: AppColors.cardSolid,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.xl)),
            onSelected: (v) {
              if (v == 'import') _import();
              if (v == 'export') _export();
            },
            itemBuilder: (ctx) => <PopupMenuEntry<String>>[
              PopupMenuItem<String>(
                value: 'import',
                child: Text('导入 JSON', style: TextStyle(color: _kInk)),
              ),
              PopupMenuItem<String>(
                value: 'export',
                child: Text('导出 JSON', style: TextStyle(color: _kInk)),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              style: TextStyle(color: _kInk, fontSize: 15),
              decoration: InputDecoration(
                hintText: '搜索名称、分类或提示词',
                hintStyle: TextStyle(color: _kGray),
                prefixIcon: Icon(Icons.search, color: _kGray, size: 20),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除搜索',
                        icon: Icon(Icons.cancel, color: _kGray, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      ),
                filled: true,
                fillColor: AppColors.cardSolid,
                contentPadding: const EdgeInsets.symmetric(vertical: 0),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    borderSide: BorderSide.none),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    borderSide: BorderSide(color: _kBlue, width: 1.5)),
              ),
            ),
          ),
          if (categories.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _chip('全部', _category == null,
                      () => setState(() => _category = null)),
                  for (final c in categories)
                    _chip(c, _category == c,
                        () => setState(() => _category = c)),
                ],
              ),
            ),
          Expanded(child: _buildList(filtered, codexHits)),
        ],
      ),
    );
  }
}

String _s(dynamic v) => v == null ? '' : '$v'.trim();

bool? _b(dynamic v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final t = v.trim().toLowerCase();
    if (t == 'true' || t == '1') return true;
    if (t == 'false' || t == '0') return false;
  }
  return null;
}

String? _sn(dynamic v) {
  final s = _s(v);
  return s.isEmpty ? null : s;
}

int? _i(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) {
    return int.tryParse(v.trim()) ?? double.tryParse(v.trim())?.toInt();
  }
  return null;
}

double? _d(dynamic v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

DateTime _parseDate(dynamic v) {
  if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
  if (v is String) {
    final parsed = DateTime.tryParse(v.trim());
    if (parsed != null) return parsed;
    final ms = int.tryParse(v.trim());
    if (ms != null) return DateTime.fromMillisecondsSinceEpoch(ms);
  }
  return DateTime.now();
}

/// FNV-1a 稳定哈希（String.hashCode 跨运行不保证一致，故自备）。
String _stableHash(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16).padLeft(8, '0');
}
