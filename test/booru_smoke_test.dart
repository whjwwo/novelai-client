import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/app_settings.dart';
import 'package:novelai_client/booru.dart';
import 'package:novelai_client/explore_logic.dart';

/// P1-4 双站冒烟：mock 数据测 Danbooru / Gelbooru 分站逻辑。
/// 双站机制完全分离——搜索标签写法、图片请求头、URL 补全、记忆设置
/// 各走各的，改一站不得串到另一站。
/// 注：搜索组装/分类拆分/分组/复制组装为 explore_logic.dart 抽取的
/// 纯函数（镜像 booru.dart / explore.dart 内联实现，尚未接线）；
/// Danbooru 帖子 API JSON 解析在 fetchPosts 内联、Gelbooru 在私有
/// _gelPost，未改 booru.dart 前无法直测，这里以缓存 JSON
/// （BooruPost.fromJson）mock 两站帖子。
void main() {
  BooruPost danPost() => BooruPost.fromJson({
        'source': 'danbooru',
        'id': 123,
        'previewUrl': 'https://cdn.donmai.us/preview.jpg',
        'sampleUrl': 'https://cdn.donmai.us/sample.jpg',
        'fileUrl': 'https://cdn.donmai.us/file.jpg',
        'width': 832,
        'height': 1216,
        'rating': 'g',
        'score': 42,
        'favCount': 7,
        'createdAt': '2026-12-20T00:00:00Z',
        'artistTags': ['some artist'],
        'copyrightTags': ['some series'],
        'characterTags': ['censored (project moon)'],
        'generalTags': ['1girl', 'convenient hair', 'smile'],
        'metaTags': ['highres'],
      });

  BooruPost gelPost() => BooruPost.fromJson({
        'source': 'gelbooru',
        'id': 456,
        'previewUrl': 'https://img4.gelbooru.com/thumbnails/x.jpg',
        'sampleUrl': 'https://img4.gelbooru.com/samples/x.jpg',
        'fileUrl': 'https://img4.gelbooru.com/images/x.jpg',
        'width': 1024,
        'height': 1024,
        'rating': 'general',
        'score': 9,
        'favCount': 0,
        'artistTags': <String>[],
        'copyrightTags': <String>[],
        'characterTags': <String>[],
        // Gelbooru dapi 不分类型，分类前全挤在常规里
        'generalTags': ['1girl', 'some artist', 'some series', 'heroine'],
        'metaTags': <String>[],
      });

  group('双站冒烟：搜索标签组装分站', () {
    List<String> dan(String q, String rating, String sort) => booruSearchTags(
        source: 'danbooru', query: q, ratingMax: rating, sort: sort);
    List<String> gel(String q, String rating, String sort) => booruSearchTags(
        source: 'gelbooru', query: q, ratingMax: rating, sort: sort);

    test('Danbooru：rating:单字母 + order:/random: 元标签', () {
      expect(dan('1girl solo', 'g', 'new'), ['1girl', 'solo', 'rating:g']);
      expect(dan('1girl', 'all', 'new'), ['1girl']);
      expect(dan('1girl', 'e', 'score'), ['1girl', 'rating:e', 'order:score']);
      expect(dan('1girl', 'q', 'fav'), ['1girl', 'rating:q', 'order:favcount']);
      expect(dan('1girl', 's', 'random'), ['1girl', 'rating:s', 'random:40']);
      expect(dan('', 'g', 'new'), ['rating:g']);
    });

    test('Danbooru：非 new 排序清掉用户 order:/random:，new 保留', () {
      expect(dan('1girl order:score', 'g', 'new'),
          ['1girl', 'order:score', 'rating:g']);
      expect(dan('1girl order:score', 'g', 'fav'),
          ['1girl', 'rating:g', 'order:favcount']);
      expect(dan('1girl random:10', 'g', 'random'),
          ['1girl', 'rating:g', 'random:40']);
    });

    test('Gelbooru：rating:全名 + sort: 元标签，fav 无排序标签', () {
      expect(
          gel('1girl solo', 'g', 'new'), ['1girl', 'solo', 'rating:general']);
      expect(gel('1girl', 's', 'score'),
          ['1girl', 'rating:sensitive', 'sort:score']);
      expect(gel('1girl', 'q', 'random'),
          ['1girl', 'rating:questionable', 'sort:random']);
      expect(gel('1girl', 'e', 'fav'), ['1girl', 'rating:explicit']);
      expect(gel('1girl', 'all', 'new'), ['1girl']);
    });

    test('Gelbooru：score/random 清掉用户 sort:，Danbooru 写法不串站', () {
      expect(gel('1girl sort:score', 'g', 'random'),
          ['1girl', 'rating:general', 'sort:random']);
      // 同一输入两站结果不同：分级与排序写法互不通用
      expect(dan('1girl', 'g', 'score'),
          isNot(equals(gel('1girl', 'g', 'score'))));
    });
  });

  group('双站冒烟：帖子解析与详情分组', () {
    test('mock 帖子往返：双站字段、pageUrl、aspect 不串', () {
      final d = danPost();
      final g = gelPost();
      expect(BooruPost.fromJson(d.toJson()).artistTags, ['some artist']);
      expect(BooruPost.fromJson(g.toJson()).source, 'gelbooru');
      expect(d.pageUrl, 'https://danbooru.donmai.us/posts/123');
      expect(
          g.pageUrl, 'https://gelbooru.com/index.php?page=post&s=view&id=456');
      expect(d.aspect, closeTo(832 / 1216, 0.001));
      expect(g.aspect, 1.0);
      final regrouped = g.copyWithTags(
        artistTags: ['some artist'],
        copyrightTags: const [],
        characterTags: const [],
        generalTags: ['1girl'],
        metaTags: const [],
      );
      expect(regrouped.source, 'gelbooru');
      expect(regrouped.id, 456);
      expect(regrouped.generalTags, ['1girl']);
    });

    test('Gelbooru 分类拆分：type 1/3/4/5 各归组，未知归常规', () {
      final g = gelPost();
      final (artist, copy, chara, general, meta) = splitGelbooruTags(
        [...g.generalTags, 'highres', 'unknown tag'],
        {
          'some_artist': 1,
          'some_series': 3,
          'heroine': 4,
          'highres': 5,
          '1girl': 0,
        },
      );
      expect(artist, ['some artist']);
      expect(copy, ['some series']);
      expect(chara, ['heroine']);
      expect(general, ['1girl', 'unknown tag']);
      expect(meta, ['highres']);
    });

    test('详情分组顺序：角色/版权/画师/常规/元数据', () {
      final d = danPost();
      final groups = exploreTagGroups(
        characterTags: d.characterTags,
        copyrightTags: d.copyrightTags,
        artistTags: d.artistTags,
        generalTags: d.generalTags,
        metaTags: d.metaTags,
      );
      expect(groups.map((e) => e.$1).toList(), ['角色', '版权', '画师', '常规', '元数据']);
      expect(groups[0].$2, ['censored (project moon)']);
      expect(groups[2].$2, ['some artist']);
    });
  });

  group('双站冒烟：复制组装', () {
    (String, int) assemble(
      BooruPost p, {
      List<String>? artists,
      bool inclArtist = true,
      bool inclCopyright = false,
      bool inclMeta = false,
      bool stripCensor = true,
    }) =>
        assembleExploreCopy(
          characterTags: p.characterTags,
          generalTags: p.generalTags,
          artists: artists ?? p.artistTags,
          copyrightTags: p.copyrightTags,
          metaTags: p.metaTags,
          inclArtist: inclArtist,
          inclCopyright: inclCopyright,
          inclMeta: inclMeta,
          stripCensor: stripCensor,
        );

    test('Danbooru 默认：角色在前、画师转 artist:、去审查、角色名不误删', () {
      final (text, removed) = assemble(danPost());
      expect(text, 'censored (project moon), 1girl, smile, artist:some artist');
      expect(removed, 1); // convenient hair
    });

    test('包含版权/元数据开关与去审查关：rating 仍必删', () {
      final p = BooruPost.fromJson({
        ...danPost().toJson(),
        'generalTags': ['1girl', 'rating:explicit', 'convenient hair'],
      });
      final (text, removed) = assemble(p, inclCopyright: true, inclMeta: true);
      expect(
          text,
          'censored (project moon), 1girl, artist:some artist, '
          'some series, highres');
      expect(removed, 2);
      final (text2, removed2) = assemble(p, stripCensor: false);
      expect(text2, contains('convenient hair'));
      expect(text2, isNot(contains('rating:')));
      expect(removed2, 1);
    });

    test('Gelbooru 画师混在常规：包含画师时去裸名只留 artist:', () {
      final g = gelPost();
      final (text, _) = assemble(g, artists: ['some artist']);
      expect(text, '1girl, some series, heroine, artist:some artist');
      final (text2, _) =
          assemble(g, artists: ['some artist'], inclArtist: false);
      expect(text2, '1girl, some artist, some series, heroine');
    });
  });

  group('双站冒烟：请求头 / URL / 记忆分站', () {
    test('图片请求头：Danbooru 无 Referer 非浏览器 UA，Gelbooru 必须带', () {
      final dan = booruImageHeaders('danbooru');
      expect(dan.containsKey('Referer'), isFalse);
      expect(dan['User-Agent'], isNot(contains('Mozilla')));
      final gel = booruImageHeaders('gelbooru');
      expect(gel['Referer'], 'https://gelbooru.com/');
      expect(gel['User-Agent'], contains('Mozilla'));
    });

    test('URL 补全分站：协议相对/站内相对/http 升级', () {
      expect(normalizeBooruUrl('//cdn.donmai.us/a.jpg', 'danbooru'),
          'https://cdn.donmai.us/a.jpg');
      expect(normalizeBooruUrl('/data/a.jpg', 'danbooru'),
          'https://danbooru.donmai.us/data/a.jpg');
      expect(normalizeBooruUrl('/images/a.jpg', 'gelbooru'),
          'https://gelbooru.com/images/a.jpg');
      expect(normalizeBooruUrl('http://img4.gelbooru.com/a.jpg', 'gelbooru'),
          'https://img4.gelbooru.com/a.jpg');
      expect(normalizeBooruUrl('', 'danbooru'), '');
      expect(normalizeBooruUrl(null, 'gelbooru'), '');
    });

    test('记忆设置双站分开：改一站不串另一站', () {
      final s = AppSettings();
      s.setExploreRating('danbooru', 'e');
      s.setExploreSort('gelbooru', 'random');
      s.setExploreQuery('danbooru', '1girl');
      s.addExploreHistory('gelbooru', 'landscape');
      expect(s.exploreRatingFor('danbooru'), 'e');
      expect(s.exploreRatingFor('gelbooru'), 'g');
      expect(s.exploreSortFor('danbooru'), 'new');
      expect(s.exploreSortFor('gelbooru'), 'random');
      expect(s.exploreQueryFor('gelbooru'), '');
      expect(s.exploreHistoryFor('danbooru'), isEmpty);
      expect(s.exploreHistoryFor('gelbooru'), ['landscape']);
    });
  });
}
