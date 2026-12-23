/// 灵感图库纯逻辑：审查标签识别与去除（beta.18 审计 P0）。
/// rating: 分级标签必删；审查类标签按开关删，避免马赛克/遮挡带进生成。

bool isRatingTag(String tag) =>
    tag.trim().toLowerCase().startsWith('rating:');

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
};

bool isCensorTag(String tag) {
  final t = tag.trim().toLowerCase().replaceAll(' ', '_');
  if (t == 'uncensored' || t == 'decensored') return false;
  return _censorExact.contains(t) ||
      t.endsWith('_censoring') ||
      t.endsWith('_censor') ||
      t.startsWith('censored_');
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

int countCensorTags(Iterable<String> tags) =>
    tags.where(isCensorTag).length;
