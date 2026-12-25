import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/app_settings.dart';

/// P0-4 设置持久化回归网：升级/改版后设置不回默认。
/// 全字段取非默认值往返（toJson → JSON 文本 → fromJson），
/// 任一字段漏写 toJson / 漏读 fromJson / 校验名单漏值都会在这里爆。
/// 新增设置字段时：往下面非默认样本与期望 key 集合各补一行，
/// 否则 key 集合断言会先提醒。
void main() {
  AppSettings nonDefault() => AppSettings(
        cancelMode: CancelMode.longPress,
        autoCollapseSheet: true,
        showQuota: false,
        defaultWidth: 1216,
        defaultHeight: 832,
        defaultSteps: 20,
        autoUpdateDict: false,
        showHintBar: false,
        showDots: false,
        completionEnabled: false,
        suggestionCount: 8,
        showCnName: false,
        showHeat: false,
        codexEnabled: false,
        dictSource: 'amenorira',
        highRefreshRate: false,
        ambientTint: false,
        promptFloatPreview: false,
        streamPreview: false,
        exportFormat: 'webp',
        exportQuality: 75,
        exploreSource: 'gelbooru',
        exploreRating: 's',
        exploreRatingDan: 'e',
        exploreRatingGel: 'q',
        exploreSortDan: 'score',
        exploreSortGel: 'random',
        exploreQueryDan: '1girl solo',
        exploreQueryGel: 'landscape',
        exploreHistoryDan: ['1girl', 'solo'],
        exploreHistoryGel: ['landscape'],
        exploreFavOnly: true,
        exploreInclArtist: false,
        exploreInclCopyright: true,
        exploreInclMeta: true,
        exploreStripCensor: false,
        autoUpscale: true,
        autoUpscaleStrip: true,
        upscaleModel: 'models-realesrgan-x4plus',
        upscaleScale: 4,
        upscaleDeep: false,
        upscaleStrip: false,
        customMetaEnabled: true,
        customMetaPositive: 'my positive',
        customMetaNegative: 'my negative',
        backgroundGenerate: false,
        notifyOnComplete: false,
        notifyPermAsked: true,
        startupPermPrompted: true,
        showMascot: false,
        autoCheckUpdate: false,
        previewUpdate: false,
        lastUpdatePromptVersion: '0.9.1-beta.18',
        genModel: 'nai-diffusion-4-5-full',
        genCfg: 6.5,
        genSampler: 'k_dpmpp_2m',
        genQuality: 'standard',
        genUcPreset: 'heavy',
        apiSite: 'custom',
        customApiBase: 'https://example.invalid/v1',
        dotsWindow: 7,
        themeMode: 2,
        aiBaseUrl: 'https://ai.example.invalid/v1',
        aiModel: 'test-model',
        aiThinking: 'high',
        aiUseNl: false,
        aiStream: false,
        aiTemperature: 1.2,
        aiTagLookup: false,
        aiLockFixedPrompt: false,
        aiAutoGenerate: false,
        aiMaxImagesEnabled: false,
        aiMaxImages: 12,
        aiVision: false,
        funcMenuCounts: {'precise': 3, 'inpaint': 1},
        funcMenuLast: 'precise',
        galleryColumns: 3,
        gallerySearchHistory: ['cat', 'dog'],
        settingsCollapsed: ['外观', '生成'],
        charAutoPosition: false,
      );

  AppSettings roundTrip(AppSettings s) => AppSettings.fromJson(
      jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);

  group('设置持久化回归网（P0-4）', () {
    test('全字段非默认往返：逐字段不回默认，二次 toJson 与首次一致', () {
      final s = nonDefault();
      final r = roundTrip(s);
      expect(r.cancelMode, CancelMode.longPress);
      expect(r.autoCollapseSheet, isTrue);
      expect(r.showQuota, isFalse);
      expect(r.defaultWidth, 1216);
      expect(r.defaultHeight, 832);
      expect(r.defaultSteps, 20);
      expect(r.autoUpdateDict, isFalse);
      expect(r.showHintBar, isFalse);
      expect(r.showDots, isFalse);
      expect(r.completionEnabled, isFalse);
      expect(r.suggestionCount, 8);
      expect(r.showCnName, isFalse);
      expect(r.showHeat, isFalse);
      expect(r.codexEnabled, isFalse);
      expect(r.dictSource, 'amenorira');
      expect(r.highRefreshRate, isFalse);
      expect(r.ambientTint, isFalse);
      expect(r.promptFloatPreview, isFalse);
      expect(r.streamPreview, isFalse);
      expect(r.exportFormat, 'webp');
      expect(r.exportQuality, 75);
      expect(r.exploreSource, 'gelbooru');
      expect(r.exploreRating, 's');
      expect(r.exploreRatingDan, 'e');
      expect(r.exploreRatingGel, 'q');
      expect(r.exploreSortDan, 'score');
      expect(r.exploreSortGel, 'random');
      expect(r.exploreQueryDan, '1girl solo');
      expect(r.exploreQueryGel, 'landscape');
      expect(r.exploreHistoryDan, ['1girl', 'solo']);
      expect(r.exploreHistoryGel, ['landscape']);
      expect(r.exploreFavOnly, isTrue);
      expect(r.exploreInclArtist, isFalse);
      expect(r.exploreInclCopyright, isTrue);
      expect(r.exploreInclMeta, isTrue);
      expect(r.exploreStripCensor, isFalse);
      expect(r.autoUpscale, isTrue);
      expect(r.autoUpscaleStrip, isTrue);
      expect(r.upscaleModel, 'models-realesrgan-x4plus');
      expect(r.upscaleScale, 4);
      expect(r.upscaleDeep, isFalse);
      expect(r.upscaleStrip, isFalse);
      expect(r.customMetaEnabled, isTrue);
      expect(r.customMetaPositive, 'my positive');
      expect(r.customMetaNegative, 'my negative');
      expect(r.backgroundGenerate, isFalse);
      expect(r.notifyOnComplete, isFalse);
      expect(r.notifyPermAsked, isTrue);
      expect(r.startupPermPrompted, isTrue);
      expect(r.showMascot, isFalse);
      expect(r.autoCheckUpdate, isFalse);
      expect(r.previewUpdate, isFalse);
      expect(r.lastUpdatePromptVersion, '0.9.1-beta.18');
      expect(r.genModel, 'nai-diffusion-4-5-full');
      expect(r.genCfg, 6.5);
      expect(r.genSampler, 'k_dpmpp_2m');
      expect(r.genQuality, 'standard');
      expect(r.genUcPreset, 'heavy');
      expect(r.apiSite, 'custom');
      expect(r.customApiBase, 'https://example.invalid/v1');
      expect(r.dotsWindow, 7);
      expect(r.themeMode, 2);
      expect(r.aiBaseUrl, 'https://ai.example.invalid/v1');
      expect(r.aiModel, 'test-model');
      expect(r.aiThinking, 'high');
      expect(r.aiUseNl, isFalse);
      expect(r.aiStream, isFalse);
      expect(r.aiTemperature, 1.2);
      expect(r.aiTagLookup, isFalse);
      expect(r.aiLockFixedPrompt, isFalse);
      expect(r.aiAutoGenerate, isFalse);
      expect(r.aiMaxImagesEnabled, isFalse);
      expect(r.aiMaxImages, 12);
      expect(r.aiVision, isFalse);
      expect(r.funcMenuCounts, {'precise': 3, 'inpaint': 1});
      expect(r.funcMenuLast, 'precise');
      expect(r.galleryColumns, 3);
      expect(r.gallerySearchHistory, ['cat', 'dog']);
      expect(r.settingsCollapsed, ['外观', '生成']);
      expect(r.charAutoPosition, isFalse);
      // 兜底：整表一致，漏字段/多字段都爆
      expect(r.toJson(), s.toJson());
    });

    test('toJson key 集合固定：新增字段必须同步补本测试', () {
      expect(nonDefault().toJson().keys.toSet(), {
        'cancelMode',
        'autoCollapseSheet',
        'showQuota',
        'defaultWidth',
        'defaultHeight',
        'defaultSteps',
        'autoUpdateDict',
        'showHintBar',
        'showDots',
        'completionEnabled',
        'suggestionCount',
        'showCnName',
        'showHeat',
        'codexEnabled',
        'dictSource',
        'highRefreshRate',
        'ambientTint',
        'promptFloatPreview',
        'streamPreview',
        'exportFormat',
        'exportQuality',
        'exploreSource',
        'exploreRating',
        'exploreRatingDan',
        'exploreRatingGel',
        'exploreSortDan',
        'exploreSortGel',
        'exploreQueryDan',
        'exploreQueryGel',
        'exploreHistoryDan',
        'exploreHistoryGel',
        'exploreFavOnly',
        'exploreInclArtist',
        'exploreInclCopyright',
        'exploreInclMeta',
        'exploreStripCensor',
        'autoUpscale',
        'autoUpscaleStrip',
        'upscaleModel',
        'upscaleScale',
        'upscaleDeep',
        'upscaleStrip',
        'customMetaEnabled',
        'customMetaPositive',
        'customMetaNegative',
        'backgroundGenerate',
        'notifyOnComplete',
        'notifyPermAsked',
        'startupPermPrompted',
        'showMascot',
        'autoCheckUpdate',
        'previewUpdate',
        'lastUpdatePromptVersion',
        'genModel',
        'genCfg',
        'genSampler',
        'genQuality',
        'genUcPreset',
        'apiSite',
        'customApiBase',
        'dotsWindow',
        'themeMode',
        'aiBaseUrl',
        'aiModel',
        'aiThinking',
        'aiUseNl',
        'aiStream',
        'aiTemperature',
        'aiTagLookup',
        'aiLockFixedPrompt',
        'aiAutoGenerate',
        'aiMaxImagesEnabled',
        'aiMaxImages',
        'aiVision',
        'funcMenuCounts',
        'funcMenuLast',
        'galleryColumns',
        'gallerySearchHistory',
        'settingsCollapsed',
        'charAutoPosition',
        'schemaVersion',
      });
    });

    test('copyWith 只改一字段，其余非默认不回默认', () {
      final s = nonDefault();
      final c = s.copyWith(themeMode: 1);
      final before = s.toJson();
      final after = c.toJson();
      expect(after['themeMode'], 1);
      for (final k in before.keys) {
        if (k == 'themeMode') continue;
        expect(after[k], before[k], reason: k);
      }
    });

    test('旧 JSON 空对象：全走默认（启动权限提示为已提示的例外）', () {
      final d = AppSettings();
      final r = AppSettings.fromJson({});
      expect(r.showQuota, d.showQuota);
      expect(r.defaultSteps, d.defaultSteps);
      expect(r.exploreStripCensor, isTrue);
      expect(r.exploreHistoryDan, isEmpty);
      expect(r.exploreHistoryGel, isEmpty);
      expect(r.funcMenuCounts, isEmpty);
      expect(r.gallerySearchHistory, isEmpty);
      expect(r.settingsCollapsed, ['词库管理']);
      // 旧文件缺此字段视为已提示，升级后不再弹窗（fromJson 既有语义）
      expect(r.startupPermPrompted, isTrue);
    });

    test('旧 JSON 只有少数字段：已有值保留，缺失走默认', () {
      final r = AppSettings.fromJson({
        'themeMode': 2,
        'exportFormat': 'jpg',
        'defaultSteps': 20,
        'showMascot': false,
      });
      expect(r.themeMode, 2);
      expect(r.exportFormat, 'jpg');
      expect(r.defaultSteps, 20);
      expect(r.showMascot, isFalse);
      expect(r.showQuota, isTrue);
      expect(r.completionEnabled, isTrue);
      expect(r.genModel, 'nai-diffusion-5-full');
      expect(r.exploreSource, 'danbooru');
    });

    test('旧版只有 exploreRating：双站沿用；新字段在场时新字段优先', () {
      final legacy = AppSettings.fromJson({'exploreRating': 'q'});
      expect(legacy.exploreRatingDan, 'q');
      expect(legacy.exploreRatingGel, 'q');
      final mixed = AppSettings.fromJson({
        'exploreRating': 'q',
        'exploreRatingDan': 'e',
      });
      expect(mixed.exploreRatingDan, 'e');
      expect(mixed.exploreRatingGel, 'q');
    });

    test('settingsCollapsed 存空列表=用户已展开，不回默认折叠', () {
      expect(AppSettings.fromJson({'settingsCollapsed': []}).settingsCollapsed,
          isEmpty);
      expect(AppSettings.fromJson({}).settingsCollapsed, ['词库管理']);
    });

    test('脏类型单字段回默认、不抛异常，其余字段不受牵连', () {
      final r = AppSettings.fromJson({
        'themeMode': 'bogus',
        'showQuota': 'yes',
        'defaultWidth': 'wide',
        'exportFormat': 'jpg',
        'defaultSteps': '20', // 数字字符串接受
      });
      expect(r.themeMode, 0);
      expect(r.showQuota, isTrue);
      expect(r.defaultWidth, 832);
      expect(r.exportFormat, 'jpg');
      expect(r.defaultSteps, 20);
    });
  });
}
