import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/app_settings.dart';
import 'package:novelai_client/explore_logic.dart';
import 'package:novelai_client/update_check.dart';

void main() {
  group('灵感图库审计 P0+P1（v0.10.0）', () {
    test('版本单源同步', () {
      expect(kAppVersion, '0.10.1-beta.1');
    });

    test('审查标签识别：censored/*_censoring/*_censor/马赛克，uncensored 不删', () {
      for (final t in [
        'censored',
        'mosaic_censoring',
        'bar_censor',
        'blur_censor',
        'convenient_censoring',
        'steam_censor',
        'hair_censor',
        'censored_nipples',
        // beta.19 完整修法：正规名（非别名）应删
        'convenient_hair',
        'convenient_leg',
        'convenient_tail',
        'has_censored_revision',
        'removable_censorship',
      ]) {
        expect(isCensorTag(t), isTrue, reason: t);
      }
      expect(isCensorTag('uncensored'), isFalse);
      expect(isCensorTag('1girl'), isFalse);
      // 正规名不删：去码、角色名、内容词、背景纹理
      for (final t in [
        'decensored',
        'censored_(project_moon)',
        'inconvenient_breasts',
        'inconvenient_tail',
        'mosaic_background',
        'mosaic_pattern',
        'kin-iro_mosaic',
        'pussy_steam',
        'steam',
        'blurry',
      ]) {
        expect(isCensorTag(t), isFalse, reason: t);
      }
    });

    test('去除审查：rating 必删，审查按开关，计数正确', () {
      final tags = ['1girl', 'censored', 'rating:explicit', 'mosaic_censoring'];
      final (kept, removed) = stripCensorTags(tags, stripCensor: true);
      expect(kept, ['1girl']);
      expect(removed, 3);
      final (kept3, removed3) = stripCensorTags(
        ['censored_(project_moon)', 'convenient_hair', 'inconvenient_breasts'],
        stripCensor: true,
      );
      expect(kept3, ['censored_(project_moon)', 'inconvenient_breasts']);
      expect(removed3, 1);
      final (kept2, removed2) = stripCensorTags(tags, stripCensor: false);
      expect(kept2, ['1girl', 'censored', 'mosaic_censoring']);
      expect(removed2, 1);
    });

    test('记忆设置往返：双站分开、包含项、去审查、历史', () {
      final s = AppSettings();
      expect(s.exploreStripCensor, isTrue);
      expect(s.exploreInclArtist, isTrue);
      s.setExploreRating('danbooru', 'e');
      s.setExploreRating('gelbooru', 'q');
      s.setExploreSort('danbooru', 'score');
      s.setExploreSort('gelbooru', 'random');
      s.setExploreQuery('danbooru', '1girl');
      s.setExploreQuery('gelbooru', 'solo');
      s.addExploreHistory('danbooru', '1girl');
      s.addExploreHistory('danbooru', 'solo');
      s.addExploreHistory('danbooru', '1girl');
      s.exploreFavOnly = true;
      s.exploreInclCopyright = true;
      s.exploreStripCensor = false;
      final r = AppSettings.fromJson(s.toJson());
      expect(r.exploreRatingDan, 'e');
      expect(r.exploreRatingGel, 'q');
      expect(r.exploreSortDan, 'score');
      expect(r.exploreSortGel, 'random');
      expect(r.exploreQueryDan, '1girl');
      expect(r.exploreQueryGel, 'solo');
      expect(r.exploreHistoryDan, ['1girl', 'solo']);
      expect(r.exploreHistoryGel, isEmpty);
      expect(r.exploreFavOnly, isTrue);
      expect(r.exploreInclCopyright, isTrue);
      expect(r.exploreStripCensor, isFalse);
      expect(r.copyWith(themeMode: 1).exploreQueryGel, 'solo');
    });

    test('旧文件迁移：只有 exploreRating 时双站沿用，不回默认', () {
      final legacy =
          AppSettings.fromJson({'exploreRating': 'q', 'themeMode': 2});
      expect(legacy.exploreRatingDan, 'q');
      expect(legacy.exploreRatingGel, 'q');
      expect(legacy.exploreSortDan, 'new');
      expect(legacy.exploreStripCensor, isTrue);
      expect(legacy.themeMode, 2);
      final dirty = AppSettings.fromJson({
        'exploreSortDan': 'bogus',
        'exploreHistoryDan': ['a', 'a', 42, 'b'],
      });
      expect(dirty.exploreSortDan, 'new');
      expect(dirty.exploreHistoryDan, ['a', 'b']);
    });
  });
}
