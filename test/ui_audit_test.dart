import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/app_settings.dart';
import 'package:novelai_client/theme.dart';
import 'package:novelai_client/update_check.dart';

void main() {
  group('界面审计 P0+P1（v0.8.75）', () {
    test('版本单源同步', () {
      expect(kAppVersion, '0.9.1-beta.16');
    });

    test('更多菜单频次：默认值与 JSON 往返，旧文件无字段不崩', () {
      final fresh = AppSettings();
      expect(fresh.funcMenuCounts, isEmpty);
      expect(fresh.funcMenuLast, '');
      // 默认 map 可写（计数自增不踩 const map）
      fresh.funcMenuCounts['assistant'] = 3;
      fresh.funcMenuLast = 'assistant';
      final restored = AppSettings.fromJson(fresh.toJson());
      expect(restored.funcMenuCounts, {'assistant': 3});
      expect(restored.funcMenuLast, 'assistant');
      // 旧设置文件（无新字段）与脏数据容错
      final legacy = AppSettings.fromJson({'themeMode': 2});
      expect(legacy.funcMenuCounts, isEmpty);
      expect(legacy.themeMode, 2);
      final dirty = AppSettings.fromJson({
        'funcMenuCounts': {'precise': '2', 'bad': -1, 'x': 'no'},
        'funcMenuLast': 42,
      });
      expect(dirty.funcMenuCounts, {'precise': 2});
      expect(dirty.funcMenuLast, '');
    });

    test('设置折叠态：默认折叠词库管理，展开后不回默认，旧文件走默认', () {
      final fresh = AppSettings();
      expect(fresh.settingsCollapsed, ['词库管理']);
      // 用户展开全部后存空列表，往返不回默认
      fresh.settingsCollapsed = [];
      expect(AppSettings.fromJson(fresh.toJson()).settingsCollapsed, isEmpty);
      // 折叠多组往返保留；旧文件缺字段走默认，其余设置不回退
      final legacy = AppSettings.fromJson({'themeMode': 2});
      expect(legacy.settingsCollapsed, ['词库管理']);
      expect(legacy.themeMode, 2);
      final folded = AppSettings.fromJson({
        'settingsCollapsed': ['关于', '日志', '关于'],
      });
      expect(folded.settingsCollapsed, ['关于', '日志']);
      // copyWith 不丢折叠态
      expect(folded.copyWith(themeMode: 1).settingsCollapsed, ['关于', '日志']);
    });

    test('深色 token 不是白块，浅色保持原值', () {
      AppColors.applyBrightness(Brightness.dark);
      for (final c in [
        AppColors.frosted,
        AppColors.capsule,
        AppColors.badge,
        AppColors.cardSolid,
        AppColors.warnBg,
      ]) {
        expect(c.computeLuminance(), lessThan(0.2),
            reason: '深色面板/胶囊/徽章底不应接近白色');
      }
      expect(AppColors.ink.computeLuminance(), greaterThan(0.8));
      AppColors.applyBrightness(Brightness.light);
      expect(AppColors.capsule, const Color(0xE0FFFFFF));
      expect(AppColors.badge, const Color(0xD9FFFFFF));
      expect(AppColors.pink, const Color(0xFFD64F8C));
    });

    testWidgets('AppEmptyState 标题/说明/动作齐全且可点', (tester) async {
      var tapped = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AppEmptyState(
            icon: Icons.search_off,
            title: '没有结果',
            message: '换个关键词试试。',
            actionLabel: '清除搜索',
            onAction: () => tapped++,
          ),
        ),
      ));
      expect(find.text('没有结果'), findsOneWidget);
      expect(find.text('换个关键词试试。'), findsOneWidget);
      await tester.tap(find.text('清除搜索'));
      expect(tapped, 1);
    });

    testWidgets('FadeScrollRow 溢出横滑不溢出报错', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            child: FadeScrollRow(children: [
              SizedBox(width: 120, height: 24, child: Text('模型')),
              SizedBox(width: 120, height: 24, child: Text('思考')),
              SizedBox(width: 120, height: 24, child: Text('规则')),
            ]),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(FadeScrollRow), const Offset(-150, 0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('Pressable 按压语义与长按', (tester) async {
      var taps = 0;
      var longPresses = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Pressable(
            semanticLabel: '生成，长按批量生成',
            onTap: () => taps++,
            onLongPress: () => longPresses++,
            child: const SizedBox(width: 80, height: 44, child: Text('生成')),
          ),
        ),
      ));
      expect(find.bySemanticsLabel('生成，长按批量生成'), findsOneWidget);
      await tester.tap(find.text('生成'));
      await tester.longPress(find.text('生成'));
      expect(taps, 1);
      expect(longPresses, 1);
    });
  });
}
