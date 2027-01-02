/// 灵感图库纯逻辑：审查标签识别与去除（beta.18 审计 P0）。
/// rating: 分级标签必删；审查类标签按开关删，避免马赛克/遮挡带进生成。

bool isRatingTag(String tag) => tag.trim().toLowerCase().startsWith('rating:');

/// 双站排序选项（审计附录3 P1-9）：Gelbooru 无收藏数排序，
/// 不再展示假「收藏数优先」（点了实际最新优先、界面还显示收藏数）。
/// Danbooru 保留 fav（order:favcount）。
List<String> exploreSortOptions(String source) => source == 'gelbooru'
    ? const ['new', 'score', 'random']
    : const ['new', 'score', 'fav', 'random'];

/// 当前站实际生效排序：Gel 存量 fav 回落最新；未知值回落最新。
String effectiveExploreSort(String source, String sort) =>
    exploreSortOptions(source).contains(sort) ? sort : 'new';

const _censorExact = <String>{
  'censored',
  'censor',
  'mosaic',
  'mosaic_censoring',
  'bar_censor',
  'blur_censor',
  'convenient_censoring',
  'steam_censor',
  'hair_censor',
  'light_censor',
  'object_censor',
  'nude_filter',
  'has_censored_revision',
  'removable_censorship',
};

bool isCensorTag(String tag) {
  final t = tag.trim().toLowerCase().replaceAll(' ', '_');
  if (t == 'uncensored' ||
      t == 'decensored' ||
      t == 'censored_(project_moon)') {
    return false;
  }
  return _censorExact.contains(t) ||
      t.endsWith('_censoring') ||
      t.endsWith('_censor') ||
      t.startsWith('censored_') ||
      t.startsWith('convenient_');
}

/// 返回 (保留标签, 去掉的审查/分级标签数)。
(List<String>, int) stripCensorTags(List<String> tags,
    {required bool stripCensor}) {
  final kept = <String>[];
  var removed = 0;
  for (final t in tags) {
    if (isRatingTag(t) || (stripCensor && isCensorTag(t))) {
      removed++;
    } else {
      kept.add(t);
    }
  }
  return (kept, removed);
}

int countCensorTags(Iterable<String> tags) => tags.where(isCensorTag).length;

/// 双站搜索标签组装（P1-4 抽取，逐行镜像 BooruApi.fetchPosts 的
/// Danbooru / Gelbooru 分支；booru.dart 尚未接线，见交付报告）。
/// 双站机制完全分离：分级写法、排序元标签互不通用，不可合并成一套。
/// ratingMax: all / g / s / q / e；sort: new / score / fav / random。
List<String> booruSearchTags({
  required String source,
  required String query,
  required String ratingMax,
  required String sort,
}) {
  final tags = <String>[];
  if (query.trim().isNotEmpty) {
    tags.addAll(query.trim().split(RegExp(r'\s+')));
  }
  if (source == 'danbooru') {
    if (ratingMax != 'all') tags.add('rating:$ratingMax');
    if (sort != 'new') {
      tags.removeWhere((t) => t.startsWith('order:'));
    }
    if (sort == 'score') tags.add('order:score');
    if (sort == 'fav') tags.add('order:favcount');
    if (sort == 'random') {
      tags.removeWhere((t) => t.startsWith('random:'));
      tags.add('random:40');
    }
  } else {
    final ratingName = const {
      'g': 'general',
      's': 'sensitive',
      'q': 'questionable',
      'e': 'explicit',
    }[ratingMax];
    if (ratingName != null) tags.add('rating:$ratingName');
    if (sort == 'score' || sort == 'random') {
      tags.removeWhere((t) => t.startsWith('sort:'));
    }
    if (sort == 'score') tags.add('sort:score');
    if (sort == 'random') tags.add('sort:random');
  }
  return tags;
}

/// Gelbooru 标签分类拆分（P1-4 抽取，镜像 classifyGelbooruPosts 的
/// split 闭包；查 type 的网络/缓存仍在 booru.dart，尚未接线）。
/// tagTypes 键为下划线名，值 1 画师 / 3 版权 / 4 角色 / 5 元数据，
/// 其余（含查不到）归常规。返回 (画师, 版权, 角色, 常规, 元数据)，
/// 各组保持原标签顺序与空格写法。
(List<String>, List<String>, List<String>, List<String>, List<String>)
    splitGelbooruTags(List<String> generalTags, Map<String, int> tagTypes) {
  final artist = <String>[], copy = <String>[], chara = <String>[];
  final general = <String>[], meta = <String>[];
  for (final t in generalTags) {
    switch (tagTypes[t.trim().replaceAll(' ', '_')] ?? 0) {
      case 1:
        artist.add(t);
        break;
      case 3:
        copy.add(t);
        break;
      case 4:
        chara.add(t);
        break;
      case 5:
        meta.add(t);
        break;
      default:
        general.add(t);
    }
  }
  return (artist, copy, chara, general, meta);
}

/// 详情页标签分组顺序（P1-4 抽取，镜像 explore.dart 详情 _group
/// 调用顺序：角色 / 版权 / 画师 / 常规 / 元数据；尚未接线）。
List<(String, List<String>)> exploreTagGroups({
  required List<String> characterTags,
  required List<String> copyrightTags,
  required List<String> artistTags,
  required List<String> generalTags,
  required List<String> metaTags,
}) =>
    [
      ('角色', characterTags),
      ('版权', copyrightTags),
      ('画师', artistTags),
      ('常规', generalTags),
      ('元数据', metaTags),
    ];

/// 复制 / 一键生图组装（P1-4 抽取，逐行镜像 explore.dart 详情
/// _assembleCounted；尚未接线）。顺序：角色 → 常规（包含画师时去掉
/// 常规里的画师裸名，只留 artist: 形式）→ 画师 → 版权 → 元数据；
/// rating: 必删，审查标签按 [stripCensor] 删。返回 (组装文本, 去掉数)。
(String, int) assembleExploreCopy({
  required List<String> characterTags,
  required List<String> generalTags,
  required List<String> artists,
  required List<String> copyrightTags,
  required List<String> metaTags,
  required bool inclArtist,
  required bool inclCopyright,
  required bool inclMeta,
  required bool stripCensor,
}) {
  final parts = <String>[
    ...characterTags,
    ...generalTags.where((t) => !inclArtist || !artists.contains(t)),
    if (inclArtist)
      for (final a in artists) 'artist:$a',
    if (inclCopyright) ...copyrightTags,
    if (inclMeta) ...metaTags,
  ];
  final (kept, removed) = stripCensorTags(parts, stripCensor: stripCensor);
  return (kept.join(', '), removed);
}
