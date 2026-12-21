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
