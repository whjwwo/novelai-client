import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/app_settings.dart';
import 'package:novelai_client/main.dart';
import 'package:novelai_client/theme.dart';
import 'package:novelai_client/update_check.dart';

GenImage _img(String path,
        {int seed = 42,
        String prompt = '1girl, solo, blue hair',
        String model = 'nai-diffusion-5-full',
        int? createdAt}) =>
    GenImage(
      path: path,
      prompt: prompt,
      uc: 'lowres',
      charPrompt: '',
      seed: seed,
      model: model,
      width: 832,
      height: 1216,
      createdAt: createdAt ?? DateTime.now().millisecondsSinceEpoch,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final tmp = await Directory.systemTemp.createTemp('gallery_audit');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
    AppColors.applyBrightness(Brightness.light);
  });

  group('画廊审计 P0+P1（v0.8.76）', () {
    test('版本单源同步', () {
      expect(kAppVersion, '0.9.1-beta.17');
    });

    test('列数/搜索历史：默认值、JSON 往返、旧文件与脏数据容错', () {
      final fresh = AppSettings();
      expect(fresh.galleryColumns, 2);
      expect(fresh.gallerySearchHistory, isEmpty);
      fresh.galleryColumns = 3;
      fresh.gallerySearchHistory = ['blue hair', 'solo'];
      final restored = AppSettings.fromJson(fresh.toJson());
      expect(restored.galleryColumns, 3);
      expect(restored.gallerySearchHistory, ['blue hair', 'solo']);
      // 旧设置文件无新字段：默认 2 列、不回退其它设置
      final legacy = AppSettings.fromJson({'themeMode': 2, 'genCfg': 6});
      expect(legacy.galleryColumns, 2);
      expect(legacy.gallerySearchHistory, isEmpty);
      expect(legacy.themeMode, 2);
      expect(legacy.genCfg, 6);
      // 脏数据：列数越界回默认，历史去重/去空/截断 8 条
      final dirty = AppSettings.fromJson({
        'galleryColumns': 9,
        'gallerySearchHistory': [' a ', 'a', '', 42, 'b'],
      });
      expect(dirty.galleryColumns, 2);
      expect(dirty.gallerySearchHistory, ['a', 'b']);
    });

    testWidgets('画廊：头部无重复计数、日期分组、重复徽章、无尺寸徽章', (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final images = [
        _img('/tmp/a.png', createdAt: now - 1000),
        _img('/tmp/b.png', createdAt: now), // 与 a 同 seed/尺寸/提示词
        _img('/tmp/c.png',
            seed: 7,
            prompt: 'landscape',
            model: 'nai-diffusion-4-5-full',
            createdAt: now),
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
      expect(find.text('画廊'), findsOneWidget);
      expect(find.textContaining('共 3 张'), findsNothing);
      expect(find.text('全部 3'), findsOneWidget);
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('重复'), findsOneWidget);
      // 尺寸徽章不再常驻卡片
      expect(find.textContaining('832×1216'), findsNothing);
      expect(find.text('2列'), findsOneWidget);

      // 筛选面板带计数
      await tester.tap(find.text('全部模型'));
      await tester.pumpAndSettle();
      expect(find.text('模型'), findsOneWidget);
      expect(find.text('V5 Full'), findsOneWidget);
      expect(find.text('2 张'), findsWidgets);
      expect(find.text('0 张'), findsWidgets); // 无图模型置灰仍显示计数
      await tester.tap(find.text('V5 Full'));
      await tester.pumpAndSettle();
      expect(find.text('找到 2 张'), findsOneWidget);
      expect(find.text('清除全部'), findsOneWidget);
    });

    testWidgets('详情：操作行高频 4+更多、双击缩放出还原钮', (tester) async {
      final images = [_img('/tmp/a.png')];
      await tester.pumpWidget(MaterialApp(
        home: ImageDetailPage(
          images: images,
          initialIndex: 0,
          onChanged: () {},
          onReuse: (_) {},
          onRegenerate: (_) {},
          onImg2Img: (_) {},
          onUpscale: (_) {},
          onInpaint: (_) {},
          onDelete: (_) {},
        ),
      ));
      await tester.pump();
      for (final label in ['收藏', '复用', '超分', '保存', '更多']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('再生成'), findsNothing);
      expect(find.text('图生图'), findsNothing);

      // 双击放大 → 还原钮出现（缩放锁翻页状态）
      final center = tester.getCenter(find.byType(PageView));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(find.text('还原'), findsOneWidget);
      await tester.tap(find.text('还原'));
      await tester.pumpAndSettle();
      expect(find.text('还原'), findsNothing);

      // 抽屉默认收起：提示词不可见；点标题展开后分段切换
      expect(find.textContaining('blue hair'), findsNothing);
      await tester.tap(find.text('生成作品'));
      await tester.pumpAndSettle();
      expect(find.text('正面'), findsWidgets);
      expect(find.textContaining('blue hair'), findsOneWidget);
      await tester.tap(find.text('负面'));
      await tester.pumpAndSettle();
      expect(find.textContaining('lowres'), findsOneWidget);
      // 操作行在展开后仍在（未被顶走）
      expect(find.text('收藏'), findsOneWidget);
      await tester.tap(find.text('生成作品'));
      await tester.pumpAndSettle();

      // 全屏开关
      await tester.tap(find.byTooltip('全屏看图'));
      await tester.pumpAndSettle();
      expect(find.text('收藏'), findsNothing);
      await tester.tap(find.byTooltip('退出全屏'));
      await tester.pumpAndSettle();
      expect(find.text('收藏'), findsOneWidget);

      // 更多里有再生成/图生图
      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();
      expect(find.text('再生成'), findsOneWidget);
      expect(find.text('图生图'), findsOneWidget);
    });
  });
}
