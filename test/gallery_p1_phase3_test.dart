import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/ambient.dart';
import 'package:novelai_client/display_mode.dart';
import 'package:novelai_client/main.dart';
import 'package:novelai_client/mascot.dart';
import 'package:novelai_client/save_export.dart';
import 'package:novelai_client/theme.dart';
import 'package:novelai_client/thumb_cache.dart';

GenImage _img(String path,
        {String prompt = '1girl, blue hair',
        String uc = 'secret_uc_word',
        String charPrompt = 'secret_char_word',
        int seed = 42}) =>
    GenImage(
      path: path,
      prompt: prompt,
      uc: uc,
      charPrompt: charPrompt,
      seed: seed,
      model: 'nai-diffusion-5-full',
      width: 832,
      height: 1216,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final tmp = await Directory.systemTemp.createTemp('gallery_p1_phase3');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
    AppColors.applyBrightness(Brightness.light);
  });

  group('P1-1 缩略图队列上限/重排队/降并发', () {
    test('上限 120：超限丢最旧，之后可重新入队', () {
      final q = ThumbQueue(cap: 120);
      for (var i = 0; i < 130; i++) {
        q.enqueue('/img/$i.png');
      }
      expect(q.length, 120);
      expect(q.contains('/img/0.png'), isFalse); // 最旧 10 张被丢
      expect(q.contains('/img/9.png'), isFalse);
      expect(q.contains('/img/129.png'), isTrue);
      // 被丢的重新入队：进队尾，又挤掉当前最旧
      final dropped = q.enqueue('/img/0.png');
      expect(dropped, '/img/10.png');
      expect(q.debugOrder.last, '/img/0.png');
    });

    test('再次请求已排队项重排队提优先级（LIFO 队尾先做）', () {
      final q = ThumbQueue(cap: 120);
      q.enqueue('a');
      q.enqueue('b');
      q.enqueue('c');
      q.touch('a'); // a 重新进入窗口
      expect(q.popNext(), 'a');
      expect(q.popNext(), 'c');
      expect(q.popNext(), 'b');
      // enqueue 已在队中同样提优先级且不重复
      q.enqueue('x');
      q.enqueue('y');
      expect(q.enqueue('x'), isNull);
      expect(q.length, 2);
      expect(q.popNext(), 'x');
    });

    test('setThrottled 降并发到 1、恢复 2', () {
      final cache = ThumbCache.instance;
      cache.setThrottled(true);
      expect(cache.debugMaxConcurrent, 1);
      cache.setThrottled(false);
      expect(cache.debugMaxConcurrent, 2);
    });
  });

  group('P1-7 清理 tmp 年龄', () {
    test('只删超过 10 分钟的 tmp，在飞的不碰', () {
      final now = DateTime(2027, 1, 3, 12);
      expect(
          ThumbCache.shouldDeleteTmp(
              now.subtract(const Duration(minutes: 1)), now),
          isFalse);
      expect(
          ThumbCache.shouldDeleteTmp(
              now.subtract(const Duration(minutes: 10)), now),
          isFalse);
      expect(
          ThumbCache.shouldDeleteTmp(
              now.subtract(const Duration(minutes: 11)), now),
          isTrue);
    });
  });

  group('P1-5/UI 氛围色 LRU 与色相钳制', () {
    setUp(() => AmbientTone.debugClearCache());

    test('绿色/金色回退中性，蓝灰保留且饱和 ≤0.15', () {
      expect(AmbientTone.clampTone(const Color(0xFF00C853)),
          AmbientTone.neutral); // 纯绿
      expect(AmbientTone.clampTone(const Color(0xFFFFC400)),
          AmbientTone.neutral); // 金黄
      expect(AmbientTone.clampTone(const Color(0xFF64DD17)),
          AmbientTone.neutral); // 黄绿
      final blue =
          HSLColor.fromColor(AmbientTone.clampTone(const Color(0xFF1565C0)));
      expect(blue.hue, inInclusiveRange(195, 265));
      expect(blue.saturation, lessThanOrEqualTo(0.15));
      // 红/粉钳到蓝灰扇区边缘，不染红不染金
      final red =
          HSLColor.fromColor(AmbientTone.clampTone(const Color(0xFFD32F2F)));
      expect(red.hue, inInclusiveRange(195, 265));
      expect(red.saturation, lessThanOrEqualTo(0.15));
      // 灰调保留灰度
      final gray =
          HSLColor.fromColor(AmbientTone.clampTone(const Color(0xFF9E9E9E)));
      expect(gray.saturation, lessThan(0.08));
    });

    test('缓存 LRU 上限 64，命中触摸后不被先淘汰', () async {
      for (var i = 0; i < 64; i++) {
        AmbientTone.debugPutCache('/img/$i.png', AmbientTone.neutral);
      }
      expect(AmbientTone.debugCacheSize, 64);
      // 命中 0 号使其变最新，再加一张应淘汰 1 号而非 0 号
      await AmbientTone.extract('/img/0.png');
      AmbientTone.debugPutCache('/img/new.png', AmbientTone.neutral);
      expect(AmbientTone.debugCacheSize, 64);
      expect(AmbientTone.debugPeekCache('/img/0.png'), isNotNull);
      expect(AmbientTone.debugPeekCache('/img/1.png'), isNull);
      expect(AmbientTone.debugPeekCache('/img/new.png'), isNotNull);
    });
  });

  group('P1-9 图片缓存分档', () {
    test('按物理短边三档', () {
      expect(imageCacheTierFor(1440), (192 << 20, 384));
      expect(imageCacheTierFor(2000), (192 << 20, 384));
      expect(imageCacheTierFor(1080), (160 << 20, 320));
      expect(imageCacheTierFor(720), (128 << 20, 256));
    });
  });

  group('P1-3 searchHay 瘦身', () {
    test('只含正面/标题/模型/类型/种子，不含 uc 与角色栏', () {
      final img = _img('/tmp/a.png');
      img.title = 'My Title';
      final hay = img.searchHay;
      expect(hay, contains('blue hair'));
      expect(hay, contains('my title'));
      expect(hay, contains('42'));
      expect(hay, isNot(contains('secret_uc_word')));
      expect(hay, isNot(contains('secret_char_word')));
    });
  });

  group('P1-8 批量删除异步分片', () {
    test('分片删除带进度，返回已处理路径', () async {
      final dir = await Directory.systemTemp.createTemp('del_chunk');
      final paths = <String>[];
      for (var i = 0; i < 7; i++) {
        final f = File('${dir.path}/$i.png');
        await f.writeAsString('x');
        paths.add(f.path);
      }
      final progress = <(int, int)>[];
      final processed = await deleteFilesChunked(paths,
          chunkSize: 3, onProgress: (d, t) => progress.add((d, t)));
      expect(processed.length, 7);
      expect(progress, [(3, 7), (6, 7), (7, 7)]);
      for (final p in paths) {
        expect(await File(p).exists(), isFalse);
      }
      await dir.delete(recursive: true);
    });

    test('取消后未处理文件保留', () async {
      final dir = await Directory.systemTemp.createTemp('del_cancel');
      final paths = <String>[];
      for (var i = 0; i < 6; i++) {
        final f = File('${dir.path}/$i.png');
        await f.writeAsString('x');
        paths.add(f.path);
      }
      var cancel = false;
      final processed = await deleteFilesChunked(paths,
          chunkSize: 2,
          onProgress: (d, t) => cancel = true,
          isCancelled: () => cancel);
      expect(processed.length, 2);
      expect(await File(paths[5]).exists(), isTrue);
      await dir.delete(recursive: true);
    });
  });

  group('P1-2/P1-4 画廊搜索防抖与收藏回调', () {
    testWidgets('搜索 150ms 防抖：停手才过滤', (tester) async {
      final images = [
        _img('/tmp/a.png', prompt: 'blue hair'),
        _img('/tmp/b.png', prompt: 'red dress', seed: 7),
      ];
      await tester.pumpWidget(MaterialApp(
        home: GalleryPage(
          images: images,
          onChanged: () {},
          onReuse: (_) {},
          onRegenerate: (_) {},
          onImg2Img: (_) {},
          onUpscale: (_) {},
          onInpaint: (_) {},
          onImport: () async => false,
        ),
      ));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'blue');
      await tester.pump();
      // 防抖窗口内尚未过滤
      expect(find.text('找到 1 张'), findsNothing);
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.text('找到 1 张'), findsOneWidget);
    });

    testWidgets('点收藏走 onFavoriteChanged（防抖落盘）不走 onChanged', (tester) async {
      var changed = 0;
      var favChanged = 0;
      final images = [_img('/tmp/a.png')];
      await tester.pumpWidget(MaterialApp(
        home: GalleryPage(
          images: images,
          onChanged: () => changed++,
          onFavoriteChanged: () => favChanged++,
          onReuse: (_) {},
          onRegenerate: (_) {},
          onImg2Img: (_) {},
          onUpscale: (_) {},
          onInpaint: (_) {},
          onImport: () async => false,
        ),
      ));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.favorite_border).first);
      await tester.pump();
      expect(images.single.favorite, isTrue);
      expect(favChanged, 1);
      expect(changed, 0);
      // 计数缓存随收藏更新
      expect(find.text('收藏 1'), findsOneWidget);
    });
  });

  group('UI 看板娘命中区', () {
    testWidgets('本体 72×88（旧 108×132 透明区吃点按）', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomRight,
            child: MascotCompanion(mood: MascotMood.idle),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.getSize(find.byType(MascotCompanion)), const Size(72, 88));
      // 清理气泡/闲时定时器
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
