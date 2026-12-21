import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/booru.dart';
import 'package:novelai_client/explore.dart';

BooruPost post(int id, String source) => BooruPost(
      source: source,
      id: id,
      previewUrl: '',
      sampleUrl: '',
      fileUrl: '',
      width: 800,
      height: 1200,
      rating: 'g',
      score: 0,
      favCount: 0,
      artistTags: const ['a'],
      copyrightTags: const [],
      characterTags: const [],
      generalTags: const [],
      metaTags: const [],
    );

void main() {
  _randomDedupTests();
  test('窗口化只构建最近一段且占位高度大于零', () {
    for (final source in ['danbooru', 'gelbooru']) {
      final posts = [for (var i = 0; i < 400; i++) post(i, source)];
      final win = masonryWindow(posts, 240, 400, 180, true);
      final built = win.cols[0].length + win.cols[1].length;
      expect(built, 160);
      expect(win.topHeights[0], greaterThan(0));
      expect(win.topHeights[1], greaterThan(0));
    }
  });
}

void _randomDedupTests() {
  test('随机去重过滤已见与当前列表且双站分开', () {
    final danSeen = {1, 2, 3};
    final gelSeen = <int>{};
    final batch = [post(2, 'danbooru'), post(4, 'danbooru'), post(4, 'danbooru'), post(5, 'danbooru')];
    expect(freshRandomPosts(batch, danSeen, {5}).map((e) => e.id), [4]);
    // Gelbooru 已见池独立，Danbooru 见过的不影响它
    expect(freshRandomPosts(batch, gelSeen, {}).map((e) => e.id), [2, 4, 5]);
  });
}
