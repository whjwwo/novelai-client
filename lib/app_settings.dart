import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';
import 'base_url_guard.dart';

/// 生成中「取消」按钮的触发方式。
enum CancelMode {
  /// 点按整个按钮即取消。
  tap,

  /// 长按才取消，防误触。
  longPress,

  /// 按钮上直接显示「取消」文字，点按取消。
  showText,
}

extension CancelModeLabel on CancelMode {
  /// 设置页里显示的中文名。
  String get label {
    switch (this) {
      case CancelMode.tap:
        return '点按整钮';
      case CancelMode.longPress:
        return '长按取消';
      case CancelMode.showText:
        return '显示取消文字';
    }
  }
}

/// 应用设置。字段可变，配合 [SettingsStore.update] 改完即落盘。
class AppSettings {
  /// 取消按钮触发方式。
  CancelMode cancelMode;

  /// 生成后是否自动收起提示词面板。
  bool autoCollapseSheet;

  /// 是否显示额度（Anlas / V5 额度）。
  bool showQuota;

  /// 默认生成宽度。
  int defaultWidth;

  /// 默认生成高度。
  int defaultHeight;

  /// 默认生成步数。
  int defaultSteps;

  /// 是否自动更新标签词典。
  bool autoUpdateDict;

  /// 主页操作提示条。
  bool showHintBar;

  /// 主页历史圆点指示。
  bool showDots;

  /// 智能补全总开关。
  bool completionEnabled;

  /// 补全建议条数（4-8）。
  int suggestionCount;

  /// 补全显示中文译名。
  bool showCnName;

  /// 补全显示热度。
  bool showHeat;

  /// 启用法典补全（已导入时）。
  bool codexEnabled;

  /// 补全词库来源：ffdkj 对照表 / amenorira / both 合并。
  String dictSource;

  /// 高刷新率（120Hz 等设备最高模式）。
  bool highRefreshRate;

  /// 界面感知图片色调（氛围呼吸）。
  bool ambientTint;

  /// 提示词界面悬浮效果图（右上小窗）。
  bool promptFloatPreview;

  /// 流式生成预览（生成中实时中间帧）。
  bool streamPreview;

  /// 保存/导出默认格式：png / jpg / webp。
  String exportFormat;

  /// JPG/WebP 导出质量（50-100）。
  int exportQuality;

  /// 灵感图库默认来源：danbooru / gelbooru。
  String exploreSource;

  /// 灵感图库默认分级：g / s / q / e（旧字段，兼容读；新版双站分开记）。
  String exploreRating;

  /// 灵感图库记忆（beta.18 审计 P0/P1）：双站分级/排序/搜索词/历史分开记，
  /// 收藏视图、详情复制包含项、去审查开关持久化，升级不回默认。
  String exploreRatingDan;
  String exploreRatingGel;
  String exploreSortDan;
  String exploreSortGel;
  String exploreQueryDan;
  String exploreQueryGel;
  List<String> exploreHistoryDan;
  List<String> exploreHistoryGel;
  bool exploreFavOnly;
  bool exploreInclArtist;
  bool exploreInclCopyright;
  bool exploreInclMeta;
  bool exploreStripCensor;

  String exploreRatingFor(String source) =>
      source == 'gelbooru' ? exploreRatingGel : exploreRatingDan;
  String exploreSortFor(String source) =>
      source == 'gelbooru' ? exploreSortGel : exploreSortDan;
  String exploreQueryFor(String source) =>
      source == 'gelbooru' ? exploreQueryGel : exploreQueryDan;
  List<String> exploreHistoryFor(String source) =>
      source == 'gelbooru' ? exploreHistoryGel : exploreHistoryDan;
  void setExploreRating(String source, String v) {
    if (source == 'gelbooru') {
      exploreRatingGel = v;
    } else {
      exploreRatingDan = v;
      exploreRating = v;
    }
  }

  void setExploreSort(String source, String v) {
    if (source == 'gelbooru') {
      // Gel 无收藏数排序（P1-9），不存假 fav。
      exploreSortGel = v == 'fav' ? 'new' : v;
    } else {
      exploreSortDan = v;
    }
  }

  void setExploreQuery(String source, String v) {
    if (source == 'gelbooru') {
      exploreQueryGel = v;
    } else {
      exploreQueryDan = v;
    }
  }

  void addExploreHistory(String source, String q) {
    final t = q.trim();
    if (t.isEmpty) return;
    final list = exploreHistoryFor(source);
    list.remove(t);
    list.insert(0, t);
    if (list.length > 8) list.removeRange(8, list.length);
  }

  /// 生图完自动超分（沿用超分面板模型/倍率）。
  bool autoUpscale;

  /// 生图完自动超分并擦除元数据（层级开关：开启必含自动超分）。
  bool autoUpscaleStrip;

  /// 超分模型目录名（面板与自动超分共用）。
  String upscaleModel;

  /// 超分倍率（面板与自动超分共用）。
  int upscaleScale;

  /// 超分深度去水印（面板与自动超分共用，擦除时生效）。
  bool upscaleDeep;

  /// 超分面板「擦除元数据」开关记忆。
  bool upscaleStrip;

  /// 自定义擦除后提示词开关：开启时擦除完成后写入下方自定义元数据。
  bool customMetaEnabled;

  /// 擦除后正面显示的提示词/符号（自由填写，持久化）。
  String customMetaPositive;

  /// 擦除后负面显示的提示词/符号（自由填写，持久化）。
  String customMetaNegative;

  /// 后台生成：生成全程前台服务保活，切后台/锁屏不中断。
  bool backgroundGenerate;

  /// 后台生成完成后发手机通知（前台时不弹，沿用应用内提示）。
  bool notifyOnComplete;

  /// 是否已主动申请过通知权限（首次开启/首次生成申请一次，拒绝后走设置跳转）。
  bool notifyPermAsked;

  /// 首次安装启动权限说明是否已提示（拒绝/稍后都不再弹，设置里可补开）。
  bool startupPermPrompted;

  /// 水苍玉看板娘：主页 Q 版陪伴小人 + 空状态/关于页展示。
  bool showMascot;

  /// 启动时自动检查 GitHub 新版本（设置里可关/手动检查）。
  bool autoCheckUpdate;

  /// 更新通道：true 预览版（默认，含 prerelease）/ false 仅正式版。
  bool previewUpdate;

  /// 上次已提示过的版本号，同一版本不反复弹窗。
  String lastUpdatePromptVersion;

  /// 参数页记忆：模型 id（重启保留）。
  String genModel;

  /// 参数页记忆：CFG。
  double genCfg;

  /// 参数页记忆：采样器。
  String genSampler;

  /// 参数页记忆：官方正面质量预设 off / light / standard。
  String genQuality;

  /// 参数页记忆：官方负面 UC 预设 none / heavy / light / human / furry。
  String genUcPreset;

  /// API 站点：official 官方 / pkppkq / pkppkq-direct / custom 自定义。
  /// 默认官方；第三方站点会看到 Token 与提示词，用户主动选择才启用。
  String apiSite;

  /// 自定义 API Base URL（apiSite=custom 时生效）。
  String customApiBase;

  /// 历史圆点窗口显示数量（默认 5，奇数 3-9，窗口随当前图滑动）。
  int dotsWindow;

  /// 主题模式：0 跟随系统 / 1 浅色 / 2 深色（默认 0）。
  int themeMode;

  /// AI 助手接口 Base URL（OpenAI 兼容，用户自配；密钥走安全存储）。
  String aiBaseUrl;

  /// AI 助手模型名。
  String aiModel;

  /// AI 助手思考强度：off / low / medium / high。
  String aiThinking;

  /// AI 助手是否附带自然语言（nl）段。
  bool aiUseNl;

  /// AI 助手流式输出（接口不支持时自动降级整包）。
  bool aiStream;

  /// AI 助手发散度 temperature 0–1.5。
  double aiTemperature;

  /// AI 助手可调用内置标签词库查词（不确定标签时先查再写）。
  bool aiTagLookup;

  /// 锁定固定正/负面：开启后助手填入保留固定正面段与当前负面，不覆盖。
  bool aiLockFixedPrompt;

  /// AI 自动生图：助手提出生图计划后弹审核，用户确认才顺序生成。
  bool aiAutoGenerate;

  /// AI 一次最多出图张数上限开关：关掉则无限制。
  bool aiMaxImagesEnabled;

  /// AI 一次最多出图张数（开关开启时生效，1–50）。
  int aiMaxImages;

  /// AI 视觉：把用户上传图与对话参考图发给模型看（模型不支持时
  /// 自动去掉图片重试）。关掉则只发文字，参考图仍可用于生图固定外貌。
  bool aiVision;

  /// 「更多」菜单各功能使用次数（precise/inpaint/presets/assistant），
  /// 菜单按频次排序，常用靠下近拇指。旧设置文件无此字段时为空。
  Map<String, int> funcMenuCounts;

  /// 「更多」菜单上次使用的功能 id，菜单里标小点提示。
  String funcMenuLast;

  /// 画廊瀑布流列数（2/3/4，默认 2 与旧版一致；新 key，旧文件缺失走默认）。
  int galleryColumns;

  /// 画廊最近搜索（最多 8 条，新 key，旧文件缺失为空）。
  List<String> gallerySearchHistory;

  /// 角色位置由 AI 决定：开启时不发送手动九宫格坐标。
  bool charAutoPosition;

  /// 设置页折叠的分组名（beta.9 设置审计 P0-5）。
  /// 默认折叠低频大块「词库管理」；旧文件缺字段走此默认，
  /// 用户展开后存空列表，升级不回默认、其余设置不受影响。
  List<String> settingsCollapsed;

  AppSettings({
    this.cancelMode = CancelMode.tap,
    this.autoCollapseSheet = false,
    this.showQuota = true,
    this.defaultWidth = 832,
    this.defaultHeight = 1216,
    this.defaultSteps = 23,
    this.autoUpdateDict = true,
    this.showHintBar = true,
    this.showDots = true,
    this.completionEnabled = true,
    this.suggestionCount = 6,
    this.showCnName = true,
    this.showHeat = true,
    this.codexEnabled = true,
    this.dictSource = 'both',
    this.highRefreshRate = true,
    this.ambientTint = true,
    this.promptFloatPreview = true,
    this.streamPreview = true,
    this.exportFormat = 'png',
    this.exportQuality = 92,
    this.exploreSource = 'danbooru',
    this.exploreRating = 'g',
    this.exploreRatingDan = 'g',
    this.exploreRatingGel = 'g',
    this.exploreSortDan = 'new',
    this.exploreSortGel = 'new',
    this.exploreQueryDan = '',
    this.exploreQueryGel = '',
    List<String>? exploreHistoryDan,
    List<String>? exploreHistoryGel,
    this.exploreFavOnly = false,
    this.exploreInclArtist = true,
    this.exploreInclCopyright = false,
    this.exploreInclMeta = false,
    this.exploreStripCensor = true,
    this.autoUpscale = false,
    this.autoUpscaleStrip = false,
    this.upscaleModel = 'models-Real-ESRGANv3-anime',
    this.upscaleScale = 2,
    this.upscaleDeep = true,
    this.upscaleStrip = true,
    this.customMetaEnabled = false,
    this.customMetaPositive = '',
    this.customMetaNegative = '',
    this.backgroundGenerate = true,
    this.notifyOnComplete = true,
    this.notifyPermAsked = false,
    this.startupPermPrompted = false,
    this.showMascot = true,
    this.autoCheckUpdate = true,
    this.previewUpdate = true,
    this.lastUpdatePromptVersion = '',
    this.genModel = 'nai-diffusion-5-full',
    this.genCfg = 5,
    this.genSampler = 'k_euler_ancestral',
    this.genQuality = 'light',
    this.genUcPreset = 'none',
    this.apiSite = 'official',
    this.customApiBase = '',
    this.dotsWindow = 5,
    this.themeMode = 0,
    this.aiBaseUrl = '',
    this.aiModel = '',
    this.aiThinking = 'medium',
    this.aiUseNl = true,
    this.aiStream = true,
    this.aiTemperature = 0.8,
    this.aiTagLookup = true,
    this.aiLockFixedPrompt = true,
    this.aiAutoGenerate = true,
    this.aiMaxImagesEnabled = true,
    this.aiMaxImages = 4,
    this.aiVision = true,
    Map<String, int>? funcMenuCounts,
    this.funcMenuLast = '',
    this.galleryColumns = 2,
    List<String>? gallerySearchHistory,
    List<String>? settingsCollapsed,
    this.charAutoPosition = true,
  })  : funcMenuCounts = funcMenuCounts ?? <String, int>{},
        gallerySearchHistory = gallerySearchHistory ?? <String>[],
        exploreHistoryDan = exploreHistoryDan ?? <String>[],
        exploreHistoryGel = exploreHistoryGel ?? <String>[],
        settingsCollapsed = settingsCollapsed ?? <String>['词库管理'];

  AppSettings copyWith({
    CancelMode? cancelMode,
    bool? autoCollapseSheet,
    bool? showQuota,
    int? defaultWidth,
    int? defaultHeight,
    int? defaultSteps,
    bool? autoUpdateDict,
    bool? showHintBar,
    bool? showDots,
    bool? completionEnabled,
    int? suggestionCount,
    bool? showCnName,
    bool? showHeat,
    bool? codexEnabled,
    String? dictSource,
    bool? highRefreshRate,
    bool? ambientTint,
    bool? promptFloatPreview,
    bool? streamPreview,
    String? exportFormat,
    int? exportQuality,
    String? exploreSource,
    String? exploreRating,
    String? exploreRatingDan,
    String? exploreRatingGel,
    String? exploreSortDan,
    String? exploreSortGel,
    String? exploreQueryDan,
    String? exploreQueryGel,
    List<String>? exploreHistoryDan,
    List<String>? exploreHistoryGel,
    bool? exploreFavOnly,
    bool? exploreInclArtist,
    bool? exploreInclCopyright,
    bool? exploreInclMeta,
    bool? exploreStripCensor,
    bool? autoUpscale,
    bool? autoUpscaleStrip,
    String? upscaleModel,
    int? upscaleScale,
    bool? upscaleDeep,
    bool? upscaleStrip,
    bool? customMetaEnabled,
    String? customMetaPositive,
    String? customMetaNegative,
    bool? backgroundGenerate,
    bool? notifyOnComplete,
    bool? notifyPermAsked,
    bool? startupPermPrompted,
    bool? showMascot,
    bool? autoCheckUpdate,
    bool? previewUpdate,
    String? lastUpdatePromptVersion,
    String? genModel,
    double? genCfg,
    String? genSampler,
    String? genQuality,
    String? genUcPreset,
    String? apiSite,
    String? customApiBase,
    int? dotsWindow,
    int? themeMode,
    String? aiBaseUrl,
    String? aiModel,
    String? aiThinking,
    bool? aiUseNl,
    bool? aiStream,
    double? aiTemperature,
    bool? aiTagLookup,
    bool? aiLockFixedPrompt,
    bool? aiAutoGenerate,
    bool? aiMaxImagesEnabled,
    int? aiMaxImages,
    bool? aiVision,
    Map<String, int>? funcMenuCounts,
    String? funcMenuLast,
    int? galleryColumns,
    List<String>? gallerySearchHistory,
    List<String>? settingsCollapsed,
    bool? charAutoPosition,
  }) {
    return AppSettings(
      cancelMode: cancelMode ?? this.cancelMode,
      autoCollapseSheet: autoCollapseSheet ?? this.autoCollapseSheet,
      showQuota: showQuota ?? this.showQuota,
      defaultWidth: defaultWidth ?? this.defaultWidth,
      defaultHeight: defaultHeight ?? this.defaultHeight,
      defaultSteps: defaultSteps ?? this.defaultSteps,
      autoUpdateDict: autoUpdateDict ?? this.autoUpdateDict,
      showHintBar: showHintBar ?? this.showHintBar,
      showDots: showDots ?? this.showDots,
      completionEnabled: completionEnabled ?? this.completionEnabled,
      suggestionCount: suggestionCount ?? this.suggestionCount,
      showCnName: showCnName ?? this.showCnName,
      showHeat: showHeat ?? this.showHeat,
      codexEnabled: codexEnabled ?? this.codexEnabled,
      dictSource: dictSource ?? this.dictSource,
      highRefreshRate: highRefreshRate ?? this.highRefreshRate,
      ambientTint: ambientTint ?? this.ambientTint,
      promptFloatPreview: promptFloatPreview ?? this.promptFloatPreview,
      streamPreview: streamPreview ?? this.streamPreview,
      exportFormat: exportFormat ?? this.exportFormat,
      exportQuality: exportQuality ?? this.exportQuality,
      exploreSource: exploreSource ?? this.exploreSource,
      exploreRating: exploreRating ?? this.exploreRating,
      exploreRatingDan: exploreRatingDan ?? this.exploreRatingDan,
      exploreRatingGel: exploreRatingGel ?? this.exploreRatingGel,
      exploreSortDan: exploreSortDan ?? this.exploreSortDan,
      exploreSortGel: exploreSortGel ?? this.exploreSortGel,
      exploreQueryDan: exploreQueryDan ?? this.exploreQueryDan,
      exploreQueryGel: exploreQueryGel ?? this.exploreQueryGel,
      exploreHistoryDan: exploreHistoryDan ?? List.of(this.exploreHistoryDan),
      exploreHistoryGel: exploreHistoryGel ?? List.of(this.exploreHistoryGel),
      exploreFavOnly: exploreFavOnly ?? this.exploreFavOnly,
      exploreInclArtist: exploreInclArtist ?? this.exploreInclArtist,
      exploreInclCopyright: exploreInclCopyright ?? this.exploreInclCopyright,
      exploreInclMeta: exploreInclMeta ?? this.exploreInclMeta,
      exploreStripCensor: exploreStripCensor ?? this.exploreStripCensor,
      autoUpscale: autoUpscale ?? this.autoUpscale,
      autoUpscaleStrip: autoUpscaleStrip ?? this.autoUpscaleStrip,
      upscaleModel: upscaleModel ?? this.upscaleModel,
      upscaleScale: upscaleScale ?? this.upscaleScale,
      upscaleDeep: upscaleDeep ?? this.upscaleDeep,
      upscaleStrip: upscaleStrip ?? this.upscaleStrip,
      customMetaEnabled: customMetaEnabled ?? this.customMetaEnabled,
      customMetaPositive: customMetaPositive ?? this.customMetaPositive,
      customMetaNegative: customMetaNegative ?? this.customMetaNegative,
      backgroundGenerate: backgroundGenerate ?? this.backgroundGenerate,
      notifyOnComplete: notifyOnComplete ?? this.notifyOnComplete,
      notifyPermAsked: notifyPermAsked ?? this.notifyPermAsked,
      startupPermPrompted: startupPermPrompted ?? this.startupPermPrompted,
      showMascot: showMascot ?? this.showMascot,
      autoCheckUpdate: autoCheckUpdate ?? this.autoCheckUpdate,
      previewUpdate: previewUpdate ?? this.previewUpdate,
      lastUpdatePromptVersion:
          lastUpdatePromptVersion ?? this.lastUpdatePromptVersion,
      genModel: genModel ?? this.genModel,
      genCfg: genCfg ?? this.genCfg,
      genSampler: genSampler ?? this.genSampler,
      genQuality: genQuality ?? this.genQuality,
      genUcPreset: genUcPreset ?? this.genUcPreset,
      apiSite: apiSite ?? this.apiSite,
      customApiBase: customApiBase ?? this.customApiBase,
      dotsWindow: dotsWindow ?? this.dotsWindow,
      themeMode: themeMode ?? this.themeMode,
      aiBaseUrl: aiBaseUrl ?? this.aiBaseUrl,
      aiModel: aiModel ?? this.aiModel,
      aiThinking: aiThinking ?? this.aiThinking,
      aiUseNl: aiUseNl ?? this.aiUseNl,
      aiStream: aiStream ?? this.aiStream,
      aiTemperature: aiTemperature ?? this.aiTemperature,
      aiTagLookup: aiTagLookup ?? this.aiTagLookup,
      aiLockFixedPrompt: aiLockFixedPrompt ?? this.aiLockFixedPrompt,
      aiAutoGenerate: aiAutoGenerate ?? this.aiAutoGenerate,
      aiMaxImagesEnabled: aiMaxImagesEnabled ?? this.aiMaxImagesEnabled,
      aiMaxImages: aiMaxImages ?? this.aiMaxImages,
      aiVision: aiVision ?? this.aiVision,
      funcMenuCounts: funcMenuCounts ?? Map.of(this.funcMenuCounts),
      funcMenuLast: funcMenuLast ?? this.funcMenuLast,
      galleryColumns: galleryColumns ?? this.galleryColumns,
      gallerySearchHistory:
          gallerySearchHistory ?? List.of(this.gallerySearchHistory),
      settingsCollapsed: settingsCollapsed ?? List.of(this.settingsCollapsed),
      charAutoPosition: charAutoPosition ?? this.charAutoPosition,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'cancelMode': cancelMode.name,
        'autoCollapseSheet': autoCollapseSheet,
        'showQuota': showQuota,
        'defaultWidth': defaultWidth,
        'defaultHeight': defaultHeight,
        'defaultSteps': defaultSteps,
        'autoUpdateDict': autoUpdateDict,
        'showHintBar': showHintBar,
        'showDots': showDots,
        'completionEnabled': completionEnabled,
        'suggestionCount': suggestionCount,
        'showCnName': showCnName,
        'showHeat': showHeat,
        'codexEnabled': codexEnabled,
        'dictSource': dictSource,
        'highRefreshRate': highRefreshRate,
        'ambientTint': ambientTint,
        'promptFloatPreview': promptFloatPreview,
        'streamPreview': streamPreview,
        'exportFormat': exportFormat,
        'exportQuality': exportQuality,
        'exploreSource': exploreSource,
        'exploreRating': exploreRating,
        'exploreRatingDan': exploreRatingDan,
        'exploreRatingGel': exploreRatingGel,
        'exploreSortDan': exploreSortDan,
        'exploreSortGel': exploreSortGel,
        'exploreQueryDan': exploreQueryDan,
        'exploreQueryGel': exploreQueryGel,
        'exploreHistoryDan': exploreHistoryDan,
        'exploreHistoryGel': exploreHistoryGel,
        'exploreFavOnly': exploreFavOnly,
        'exploreInclArtist': exploreInclArtist,
        'exploreInclCopyright': exploreInclCopyright,
        'exploreInclMeta': exploreInclMeta,
        'exploreStripCensor': exploreStripCensor,
        'autoUpscale': autoUpscale,
        'autoUpscaleStrip': autoUpscaleStrip,
        'upscaleModel': upscaleModel,
        'upscaleScale': upscaleScale,
        'upscaleDeep': upscaleDeep,
        'upscaleStrip': upscaleStrip,
        'customMetaEnabled': customMetaEnabled,
        'customMetaPositive': customMetaPositive,
        'customMetaNegative': customMetaNegative,
        'backgroundGenerate': backgroundGenerate,
        'notifyOnComplete': notifyOnComplete,
        'notifyPermAsked': notifyPermAsked,
        'startupPermPrompted': startupPermPrompted,
        'showMascot': showMascot,
        'autoCheckUpdate': autoCheckUpdate,
        'previewUpdate': previewUpdate,
        'lastUpdatePromptVersion': lastUpdatePromptVersion,
        'genModel': genModel,
        'genCfg': genCfg,
        'genSampler': genSampler,
        'genQuality': genQuality,
        'genUcPreset': genUcPreset,
        'apiSite': apiSite,
        'customApiBase': customApiBase,
        'dotsWindow': dotsWindow,
        'themeMode': themeMode,
        'aiBaseUrl': aiBaseUrl,
        'aiModel': aiModel,
        'aiThinking': aiThinking,
        'aiUseNl': aiUseNl,
        'aiStream': aiStream,
        'aiTemperature': aiTemperature,
        'aiTagLookup': aiTagLookup,
        'aiLockFixedPrompt': aiLockFixedPrompt,
        'aiAutoGenerate': aiAutoGenerate,
        'aiMaxImagesEnabled': aiMaxImagesEnabled,
        'aiMaxImages': aiMaxImages,
        'aiVision': aiVision,
        'funcMenuCounts': funcMenuCounts,
        'funcMenuLast': funcMenuLast,
        'galleryColumns': galleryColumns,
        'gallerySearchHistory': gallerySearchHistory,
        'settingsCollapsed': settingsCollapsed,
        'charAutoPosition': charAutoPosition,
        'schemaVersion': SettingsStore.schemaVersion,
      };

  /// 容错解析：缺字段、类型不对、枚举名不认识都回落到该字段的默认值，
  /// 不抛异常。数值接受 int / double / 数字字符串。
  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final defaults = AppSettings();
    return AppSettings(
      cancelMode: _parseCancelMode(json['cancelMode']) ?? defaults.cancelMode,
      autoCollapseSheet:
          _parseBool(json['autoCollapseSheet']) ?? defaults.autoCollapseSheet,
      showQuota: _parseBool(json['showQuota']) ?? defaults.showQuota,
      defaultWidth: ((_parseInt(json['defaultWidth']) ?? defaults.defaultWidth)
              .clamp(64, 4096))
          .toInt(),
      defaultHeight:
          ((_parseInt(json['defaultHeight']) ?? defaults.defaultHeight)
                  .clamp(64, 4096))
              .toInt(),
      defaultSteps: ((_parseInt(json['defaultSteps']) ?? defaults.defaultSteps)
              .clamp(1, 50))
          .toInt(),
      autoUpdateDict:
          _parseBool(json['autoUpdateDict']) ?? defaults.autoUpdateDict,
      showHintBar: _parseBool(json['showHintBar']) ?? defaults.showHintBar,
      showDots: _parseBool(json['showDots']) ?? defaults.showDots,
      completionEnabled:
          _parseBool(json['completionEnabled']) ?? defaults.completionEnabled,
      suggestionCount:
          (_parseInt(json['suggestionCount']) ?? defaults.suggestionCount)
              .clamp(4, 8)
              .toInt(),
      showCnName: _parseBool(json['showCnName']) ?? defaults.showCnName,
      showHeat: _parseBool(json['showHeat']) ?? defaults.showHeat,
      codexEnabled: _parseBool(json['codexEnabled']) ?? defaults.codexEnabled,
      dictSource:
          const ['ffdkj', 'amenorira', 'both'].contains(json['dictSource'])
              ? json['dictSource'] as String
              : defaults.dictSource,
      highRefreshRate:
          _parseBool(json['highRefreshRate']) ?? defaults.highRefreshRate,
      ambientTint: _parseBool(json['ambientTint']) ?? defaults.ambientTint,
      promptFloatPreview:
          _parseBool(json['promptFloatPreview']) ?? defaults.promptFloatPreview,
      streamPreview:
          _parseBool(json['streamPreview']) ?? defaults.streamPreview,
      exportFormat: const ['png', 'jpg', 'webp'].contains(json['exportFormat'])
          ? json['exportFormat'] as String
          : defaults.exportFormat,
      exportQuality:
          (_parseInt(json['exportQuality']) ?? defaults.exportQuality)
              .clamp(50, 100)
              .toInt(),
      exploreSource:
          const ['danbooru', 'gelbooru'].contains(json['exploreSource'])
              ? json['exploreSource'] as String
              : defaults.exploreSource,
      exploreRating:
          const ['all', 'g', 's', 'q', 'e'].contains(json['exploreRating'])
              ? json['exploreRating'] as String
              : defaults.exploreRating,
      // 双站分级：新字段缺失时沿用旧 exploreRating，两站不回默认
      exploreRatingDan: _parseRating(json['exploreRatingDan']) ??
          _parseRating(json['exploreRating']) ??
          defaults.exploreRatingDan,
      exploreRatingGel: _parseRating(json['exploreRatingGel']) ??
          _parseRating(json['exploreRating']) ??
          defaults.exploreRatingGel,
      exploreSortDan:
          _parseSort(json['exploreSortDan']) ?? defaults.exploreSortDan,
      // Gel 无收藏数排序（P1-9）：存量 fav 回落最新，不再假排序；
      // Dan 的 fav 保留（order:favcount 真排序）。
      exploreSortGel: (_parseSort(json['exploreSortGel']) ??
                  defaults.exploreSortGel) ==
              'fav'
          ? 'new'
          : (_parseSort(json['exploreSortGel']) ?? defaults.exploreSortGel),
      exploreQueryDan: json['exploreQueryDan'] is String
          ? json['exploreQueryDan'] as String
          : defaults.exploreQueryDan,
      exploreQueryGel: json['exploreQueryGel'] is String
          ? json['exploreQueryGel'] as String
          : defaults.exploreQueryGel,
      exploreHistoryDan: _parseStringList(json['exploreHistoryDan']),
      exploreHistoryGel: _parseStringList(json['exploreHistoryGel']),
      exploreFavOnly:
          _parseBool(json['exploreFavOnly']) ?? defaults.exploreFavOnly,
      exploreInclArtist:
          _parseBool(json['exploreInclArtist']) ?? defaults.exploreInclArtist,
      exploreInclCopyright: _parseBool(json['exploreInclCopyright']) ??
          defaults.exploreInclCopyright,
      exploreInclMeta:
          _parseBool(json['exploreInclMeta']) ?? defaults.exploreInclMeta,
      exploreStripCensor:
          _parseBool(json['exploreStripCensor']) ?? defaults.exploreStripCensor,
      // 层级一致性：擦除开关开启则自动超分必开（旧数据/手改文件兜底）
      autoUpscale: (_parseBool(json['autoUpscale']) ?? defaults.autoUpscale) ||
          (_parseBool(json['autoUpscaleStrip']) ?? false),
      autoUpscaleStrip:
          _parseBool(json['autoUpscaleStrip']) ?? defaults.autoUpscaleStrip,
      upscaleModel: const [
        'models-Real-ESRGANv3-anime',
        'models-Real-ESRGAN-anime',
        'models-RealeSR-general-v3',
        'models-illustrationjanai-span',
        'models-nomosuni-span',
        'models-realesrgan-x4plus'
      ].contains(json['upscaleModel'])
          ? json['upscaleModel'] as String
          : defaults.upscaleModel,
      upscaleScale: const [2, 3, 4].contains(_parseInt(json['upscaleScale']))
          ? _parseInt(json['upscaleScale'])!
          : defaults.upscaleScale,
      upscaleDeep: _parseBool(json['upscaleDeep']) ?? defaults.upscaleDeep,
      upscaleStrip: _parseBool(json['upscaleStrip']) ?? defaults.upscaleStrip,
      customMetaEnabled:
          _parseBool(json['customMetaEnabled']) ?? defaults.customMetaEnabled,
      customMetaPositive: json['customMetaPositive'] is String
          ? json['customMetaPositive'] as String
          : defaults.customMetaPositive,
      customMetaNegative: json['customMetaNegative'] is String
          ? json['customMetaNegative'] as String
          : defaults.customMetaNegative,
      backgroundGenerate:
          _parseBool(json['backgroundGenerate']) ?? defaults.backgroundGenerate,
      notifyOnComplete:
          _parseBool(json['notifyOnComplete']) ?? defaults.notifyOnComplete,
      notifyPermAsked:
          _parseBool(json['notifyPermAsked']) ?? defaults.notifyPermAsked,
      // 旧版本升级用户已有设置文件：缺字段视为已提示，不在升级后弹窗
      startupPermPrompted: _parseBool(json['startupPermPrompted']) ?? true,
      showMascot: _parseBool(json['showMascot']) ?? defaults.showMascot,
      autoCheckUpdate:
          _parseBool(json['autoCheckUpdate']) ?? defaults.autoCheckUpdate,
      previewUpdate:
          _parseBool(json['previewUpdate']) ?? defaults.previewUpdate,
      lastUpdatePromptVersion: (json['lastUpdatePromptVersion'] is String)
          ? json['lastUpdatePromptVersion'] as String
          : defaults.lastUpdatePromptVersion,
      genModel: const [
        'nai-diffusion-5-full',
        'nai-diffusion-5-curated',
        'nai-diffusion-4-5-full',
        'nai-diffusion-4-5-curated'
      ].contains(json['genModel'])
          ? json['genModel'] as String
          : defaults.genModel,
      genCfg: ((_parseDouble(json['genCfg']) ?? defaults.genCfg).clamp(1, 10))
          .toDouble(),
      genSampler: const ['k_euler_ancestral', 'k_dpmpp_2m', 'k_euler']
              .contains(json['genSampler'])
          ? json['genSampler'] as String
          : defaults.genSampler,
      genQuality:
          const ['off', 'light', 'standard'].contains(json['genQuality'])
              ? json['genQuality'] as String
              : defaults.genQuality,
      genUcPreset: const ['none', 'heavy', 'light', 'human', 'furry']
              .contains(json['genUcPreset'])
          ? json['genUcPreset'] as String
          : defaults.genUcPreset,
      apiSite: const ['official', 'pkppkq', 'pkppkq-direct', 'custom']
              .contains(json['apiSite'])
          ? json['apiSite'] as String
          : defaults.apiSite,
      // 审计 P1-1：存量地址读入即清洗（剥 userinfo/query，公网 http 清空）
      customApiBase: json['customApiBase'] is String
          ? sanitizeBaseUrlOrEmpty(json['customApiBase'] as String)
          : defaults.customApiBase,
      dotsWindow: const [3, 5, 7, 9].contains(_parseInt(json['dotsWindow']))
          ? _parseInt(json['dotsWindow'])!
          : defaults.dotsWindow,
      themeMode: const [0, 1, 2].contains(_parseInt(json['themeMode']))
          ? _parseInt(json['themeMode'])!
          : defaults.themeMode,
      aiBaseUrl: json['aiBaseUrl'] is String
          ? sanitizeBaseUrlOrEmpty(json['aiBaseUrl'] as String)
          : '',
      aiModel: json['aiModel'] is String ? json['aiModel'] as String : '',
      aiThinking:
          const ['off', 'low', 'medium', 'high'].contains(json['aiThinking'])
              ? json['aiThinking'] as String
              : defaults.aiThinking,
      aiUseNl: _parseBool(json['aiUseNl']) ?? defaults.aiUseNl,
      aiStream: _parseBool(json['aiStream']) ?? defaults.aiStream,
      aiTemperature:
          (_parseDouble(json['aiTemperature']) ?? defaults.aiTemperature)
              .clamp(0.0, 1.5),
      aiTagLookup: _parseBool(json['aiTagLookup']) ?? defaults.aiTagLookup,
      aiLockFixedPrompt:
          _parseBool(json['aiLockFixedPrompt']) ?? defaults.aiLockFixedPrompt,
      aiAutoGenerate:
          _parseBool(json['aiAutoGenerate']) ?? defaults.aiAutoGenerate,
      aiMaxImagesEnabled:
          _parseBool(json['aiMaxImagesEnabled']) ?? defaults.aiMaxImagesEnabled,
      aiMaxImages: ((_parseInt(json['aiMaxImages']) ?? defaults.aiMaxImages)
              .clamp(1, 50))
          .toInt(),
      aiVision: _parseBool(json['aiVision']) ?? defaults.aiVision,
      funcMenuCounts: _parseCounts(json['funcMenuCounts']),
      funcMenuLast: json['funcMenuLast'] is String
          ? json['funcMenuLast'] as String
          : defaults.funcMenuLast,
      galleryColumns:
          const [2, 3, 4].contains(_parseInt(json['galleryColumns']))
              ? _parseInt(json['galleryColumns'])!
              : defaults.galleryColumns,
      gallerySearchHistory: _parseStringList(json['gallerySearchHistory']),
      // 缺字段=旧文件走默认折叠词库；存了空列表=用户已展开，不回默认
      settingsCollapsed: json['settingsCollapsed'] is List
          ? _parseStringList(json['settingsCollapsed'], max: 32)
          : defaults.settingsCollapsed,
      charAutoPosition:
          _parseBool(json['charAutoPosition']) ?? defaults.charAutoPosition,
    );
  }

  static String? _parseRating(Object? v) =>
      const ['all', 'g', 's', 'q', 'e'].contains(v) ? v as String : null;

  static String? _parseSort(Object? v) =>
      const ['new', 'score', 'fav', 'random'].contains(v) ? v as String : null;

  static List<String> _parseStringList(Object? value, {int max = 8}) {
    if (value is! List) return <String>[];
    final out = <String>[];
    for (final e in value) {
      if (e is String && e.trim().isNotEmpty && !out.contains(e.trim())) {
        out.add(e.trim());
      }
      if (out.length >= max) break;
    }
    return out;
  }

  static Map<String, int> _parseCounts(Object? value) {
    if (value is! Map) return <String, int>{};
    final out = <String, int>{};
    value.forEach((k, v) {
      final n = _parseInt(v);
      if (k is String && n != null && n > 0) out[k] = n;
    });
    return out;
  }

  static CancelMode? _parseCancelMode(Object? value) {
    if (value is String) {
      for (final mode in CancelMode.values) {
        if (mode.name == value) return mode;
      }
      return null;
    }
    if (value is int && value >= 0 && value < CancelMode.values.length) {
      return CancelMode.values[value];
    }
    return null;
  }

  static bool? _parseBool(Object? value) {
    if (value is bool) return value;
    if (value is String) {
      if (value == 'true') return true;
      if (value == 'false') return false;
    }
    return null;
  }

  static double? _parseDouble(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim());
    return null;
  }

  static int? _parseInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }
}

/// 设置持久化单例：文档目录下的 `app_settings.json`。
///
/// 启动时 [init] 读一次；之后读 [settings]，改设置用 [update]
/// （改完自动落盘）或直接改字段后调 [save]。
/// 文件不存在 / 内容损坏时用默认值，不崩、不覆盖原文件，
/// 直到下一次 [save] 才写回。
/// 主题模式变更通知（0跟随系统/1浅/2深），设置页改后 NovelAiApp 重建。
final ValueNotifier<int> themeModeNotifier = ValueNotifier(0);

class SettingsStore {
  SettingsStore._();

  static final SettingsStore instance = SettingsStore._();

  factory SettingsStore() => instance;

  static const String _fileName = 'app_settings.json';

  /// 设置文件结构版本。升级只新增字段带默认值，旧值永不回退；
  /// 未知字段（未来版本写入）保存时原样保留，不丢弃。
  static const int schemaVersion = 2;

  Map<String, dynamic> _unknownKeys = {};

  AppSettings _settings = AppSettings();
  File? _file;
  bool _initialized = false;

  bool get initialized => _initialized;

  /// 当前设置。[init] 之前是默认值。
  AppSettings get settings => _settings;

  /// 启动时调用一次：从文档目录读 `app_settings.json`。
  /// 重复调用直接返回，不会覆盖内存中已修改但未落盘的值。
  Future<void> init() async {
    if (_initialized) return;
    final file = await _resolveFile();
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          _settings = AppSettings.fromJson(map);
          final known = _settings.toJson().keys.toSet();
          _unknownKeys = {
            for (final e in map.entries)
              if (!known.contains(e.key)) e.key: e.value,
          };
          AppLog.instance.info('设置',
              '已加载持久设置 schema=${map['schemaVersion'] ?? 1} 字段=${map.length} 未知保留=${_unknownKeys.length} 导出=${_settings.exportFormat}/q${_settings.exportQuality} 步数=${_settings.defaultSteps} 高刷=${_settings.highRefreshRate} 超分=${_settings.upscaleModel} x${_settings.upscaleScale} 擦除=${_settings.upscaleStrip} 深度=${_settings.upscaleDeep} 自动超分=${_settings.autoUpscale}/${_settings.autoUpscaleStrip}');
        }
      } else {
        AppLog.instance.info('设置', '无历史设置文件，使用默认值（首次启动）');
      }
    } catch (e) {
      // 文件损坏 / 读失败：保留默认值，不让启动崩掉，也不覆盖原文件。
      _settings = AppSettings();
      AppLog.instance.error('设置', '设置文件读取失败，暂用默认值（原文件保留）：$e');
    }
    _initialized = true;
    themeModeNotifier.value = _settings.themeMode;
  }

  Future<void> _saveChain = Future<void>.value();

  /// 把当前 [settings] 写回 `app_settings.json`。
  /// 未 [init] 时也能调，会自行定位文档目录。
  ///
  /// 串行化 + 原子替换：此前多次 save() 并发 writeAsString 会互相
  /// 截断同一文件，写出损坏 JSON，下次启动解析失败回落默认值
  /// （超分模型/倍率「记不住」即源于此）。现在所有保存排队执行，
  /// 先写临时文件再 rename 覆盖，任何时刻文件都完整。
  Future<void> save() {
    final task = _saveChain.then((_) => _saveNow());
    // 链上吞掉单次失败，避免一次写失败堵死后续保存；调用方仍能拿到异常。
    _saveChain = task.catchError((_) {});
    return task;
  }

  Future<void> _saveNow() async {
    final file = await _resolveFile();
    await file.parent.create(recursive: true);
    const encoder = JsonEncoder.withIndent('  ');
    // 未知字段原样保留在前，当前字段覆盖其上：升级/降级都不丢设置。
    final merged = <String, dynamic>{..._unknownKeys, ..._settings.toJson()};
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      encoder.convert(merged),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  /// 便捷改设置：`update((s) => s.showQuota = false)`，改完自动落盘。
  Future<void> update(void Function(AppSettings settings) mutate) async {
    mutate(_settings);
    await save();
  }

  Future<File> _resolveFile() async {
    final cached = _file;
    if (cached != null) return cached;
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$_fileName');
    _file = file;
    return file;
  }
}
