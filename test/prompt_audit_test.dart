import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/main.dart';
import 'package:novelai_client/characters.dart';
import 'package:novelai_client/prompt_tools.dart';
import 'package:novelai_client/update_check.dart';

void main() {
  group('提示词审计 P0+P1（v0.9.1-beta.1）', () {
    test('版本单源同步', () {
      expect(kAppVersion, '0.9.1-beta.12');
    });

    test('补全行数预算：编辑区至少留约6行不被遮挡', () {
      // 常规面板 680、正面 chrome 242：预算 (680-242-132-52)/62=4 行
      expect(
          completionVisibleRows(
              sheetHeight: 680,
              chromeHeight: 242,
              suggestionCount: 6,
              suggestionTotal: 40),
          4);
      // 面板更高时恢复设置行数
      expect(
          completionVisibleRows(
              sheetHeight: 900,
              chromeHeight: 242,
              suggestionCount: 6,
              suggestionTotal: 40),
          6);
      // 候选少时按候选折半，不留空行
      expect(
          completionVisibleRows(
              sheetHeight: 680,
              chromeHeight: 242,
              suggestionCount: 6,
              suggestionTotal: 3),
          2);
      // 极矮面板也至少 2 行，编辑区靠 Expanded 兜底可见
      expect(
          completionVisibleRows(
              sheetHeight: 420,
              chromeHeight: 316,
              suggestionCount: 8,
              suggestionTotal: 40),
          2);
      expect(
          completionVisibleRows(
              sheetHeight: 680,
              chromeHeight: 242,
              suggestionCount: 6,
              suggestionTotal: 0),
          0);
    });

    test('键盘时面板只占键盘上方、补全让位编辑行（beta.8）', () {
      // 无键盘保持整屏比例
      expect(
          promptSheetHeight(
              screenHeight: 900, keyboardHeight: 0, topPadding: 24, factor: 0.85),
          765);
      // 键盘 360：面板=900-360-24-12=504，完整落在键盘上方不被顶出
      expect(
          promptSheetHeight(
              screenHeight: 900,
              keyboardHeight: 360,
              topPadding: 24,
              factor: 0.85),
          504);
      // 键盘时补全最多 2 行，编辑区保底 108（约4行）始终可见
      expect(
          completionVisibleRows(
              sheetHeight: 504,
              chromeHeight: 176,
              suggestionCount: 8,
              suggestionTotal: 40,
              editorMinHeight: 108,
              keyboardOpen: true),
          2);
      // 面板更矮时只出 1 行，不挤没编辑区
      expect(
          completionVisibleRows(
              sheetHeight: 440,
              chromeHeight: 176,
              suggestionCount: 8,
              suggestionTotal: 40,
              editorMinHeight: 108,
              keyboardOpen: true),
          1);
      // 角色页 chrome 更大同样封顶
      expect(
          completionVisibleRows(
              sheetHeight: 504,
              chromeHeight: 250,
              suggestionCount: 8,
              suggestionTotal: 40,
              editorMinHeight: 108,
              keyboardOpen: true),
          1);
    });

    test('费用短文案单行不折行', () {
      expect(promptCostLabel(inQuota: true, refCount: 1, costAnlas: 5),
          '额度内 · 参考−5');
      expect(promptCostLabel(inQuota: true, refCount: 3, costAnlas: 15),
          '额度内 · 参考−15');
      expect(promptCostLabel(inQuota: true, refCount: 0, costAnlas: 0),
          '额度内 · 约−0.06%');
      expect(promptCostLabel(inQuota: false, refCount: 0, costAnlas: 18),
          '约 −18 Anlas');
    });

    test('字数/标签/token 估算，权重组内逗号不拆标签', () {
      final s = promptStats('1girl, 1.3::blue hair, red eyes::, smile');
      expect(s.tags, 3);
      expect(s.chars, '1girl, 1.3::blue hair, red eyes::, smile'.length);
      expect(s.approxTokens, greaterThan(3));
      expect(promptStats('').tags, 0);
      expect(promptStats('微笑, 长发').approxTokens, greaterThanOrEqualTo(4));
    });

    test('重复标签检测（负面 chibi 两次、权重外壳归一）', () {
      expect(duplicatePromptTags('chibi, lowres, chibi'), ['chibi']);
      expect(duplicatePromptTags('1.2::smile::, smile'), ['1.2::smile::']);
      expect(duplicatePromptTags('smile, blush'), isEmpty);
      // 权重组整段不误报
      expect(duplicatePromptTags('1.3::a, b::, a'), isEmpty);
    });

    test('未闭合权重/括号检查', () {
      expect(unclosedPromptIssues('{{smile}'), isNotEmpty);
      expect(unclosedPromptIssues('1.3::smile'), isNotEmpty);
      expect(unclosedPromptIssues('(smile'), isNotEmpty);
      expect(
          unclosedPromptIssues('1.3::smile::, {{blush}}, (red eyes)'), isEmpty);
    });

    test('一键格式化：逗号空格统一、去重去空、权重组不动、不补画师空格', () {
      final r =
          formatPrompt('smile,blush,  smile ,, 1.3::blue hair, red eyes::,');
      expect(r.text, 'smile, blush, 1.3::blue hair, red eyes::');
      expect(r.removedDuplicates, 1);
      // artist 粘连不自动补空格（只警告手动修）
      expect(
          formatPrompt('artist:trn_8::, smile').text, 'artist:trn_8::, smile');
      expect(formatPrompt('smile, blush').changed, isFalse);
    });

    test('查找替换计数/全部替换/下一个（大小写不敏感）', () {
      expect(countOccurrences('Blue hair, blue eyes', 'blue'), 2);
      final r = replaceAllInsensitive('Blue hair, blue eyes', 'blue', 'red');
      expect(r.$1, 'red hair, red eyes');
      expect(r.$2, 2);
      expect(nextOccurrence('a blue b blue', 'blue', 3), 9);
      expect(nextOccurrence('a blue b', 'blue', 6), 2); // 绕回
      expect(nextOccurrence('abc', 'x', 0), -1);
    });

    test('九宫格最近格：自由坐标也有选中格', () {
      expect(nearestGridIndex(0.4, 0.48), 4); // 中心
      expect(nearestGridIndex(0.25, 0.25), 0);
      expect(nearestGridIndex(0.75, 0.75), 8);
      expect(kGridLabels[nearestGridIndex(0.25, 0.5)], '左中');
    });

    test('撤销栈：连续打字合并一步，整段操作单独成步，重做可用', () {
      final st = PromptUndoStack();
      st.record('a', nowMs: 0);
      st.record('ab', nowMs: 200); // 合并，不新增
      st.record('abc', nowMs: 400);
      expect(st.undo('abcd'), 'a');
      expect(st.canUndo, isFalse);
      expect(st.redo('a'), 'abcd');
      st.record('abcd', nowMs: 5000, force: true);
      expect(st.undo('formatted'), 'abcd');
    });

    test('角色名字持久化往返与旧数据兼容', () {
      final c = CharSlotData(name: '凌霜', prompt: 'red eyes');
      final d = CharSlotData.fromJson(c.toJson());
      expect(d.name, '凌霜');
      expect(d.displayName(0), '凌霜');
      final legacy = CharSlotData.fromJson({'prompt': 'a'});
      expect(legacy.name, '');
      expect(legacy.displayName(1), '角色2');
      expect(c.copy().name, '凌霜');
    });

    testWidgets('权重高亮渲染不改原文（浅底+下划线+数字徽章）', (tester) async {
      final c =
          HighlightController(text: '1.3::smile::, {{blush}}, -0.5::chibi::');
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: TextField(controller: c, maxLines: null)),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(c.text, '1.3::smile::, {{blush}}, -0.5::chibi::');
      c.dispose();
    });

    test('历史快照 JSON 往返与标签差异', () {
      final snap = PromptSnapshot(
        createdAt: 123,
        label: '自动快照',
        prompt: 'smile, blue hair',
        uc: 'lowres',
        characters: [CharSlotData(name: '凌霜', prompt: 'red eyes')],
      );
      final back = PromptSnapshot.fromJson(snap.toJson());
      expect(back.prompt, snap.prompt);
      expect(back.characters.single.name, '凌霜');
      expect(back.fingerprint, snap.fingerprint);
      final diff = snapshotTagDiff(snap, 'smile, red hair', 'lowres, chibi');
      expect(diff.$1, containsAll(['red hair', 'chibi']));
      expect(diff.$2, ['blue hair']);
    });
  });
}
