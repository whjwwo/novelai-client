import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/api.dart';
import 'package:novelai_client/characters.dart';
import 'package:novelai_client/index_store.dart';
import 'package:novelai_client/presets.dart';
import 'package:novelai_client/save_export.dart';

Uint8List pngBytes(int n) {
  final b = Uint8List(n);
  b.setRange(0, 8, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  for (var i = 8; i < n; i++) {
    b[i] = i % 251;
  }
  return b;
}

void main() {
  group('P0-1 双扣：降级重发只认端点不支持', () {
    test('404/405/415 零帧非 V5 才降级', () {
      for (final code in [404, 405, 415]) {
        expect(
            shouldDegradeStreamToZip(isV5: false, frames: 0, statusCode: code),
            isTrue,
            reason: 'HTTP $code');
      }
    });
    test('400/422/5xx/断连(null)绝不自动重发', () {
      for (final code in [400, 422, 500, 502, 503, 504, null]) {
        expect(
            shouldDegradeStreamToZip(isV5: false, frames: 0, statusCode: code),
            isFalse,
            reason: 'HTTP $code');
      }
    });
    test('已收帧或 V5 永不降级', () {
      expect(shouldDegradeStreamToZip(isV5: false, frames: 1, statusCode: 404),
          isFalse);
      expect(shouldDegradeStreamToZip(isV5: true, frames: 0, statusCode: 404),
          isFalse);
    });
    test('源码无断连降级重发路径', () {
      final api = File('lib/api.dart').readAsStringSync();
      expect(api, isNot(contains('3s 后自动降级')));
      expect(api, contains('不自动重发防双扣'));
      expect(api, contains('shouldDegradeStreamToZip('));
    });
  });

  group('P0-2/P0-3 看门狗脱钩与取消竞态（源码锁）', () {
    final api = File('lib/api.dart').readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();
    test('onProgress 无条件回调，预览只控显示', () {
      expect(api, contains('onProgress?.call(); // 无条件'));
      expect(api, contains('任意帧到达都算进展'));
      expect(main, contains('onProgress: () {'));
    });
    test('看门狗阈值 210s > 响应头超时 180s，触发给冷却刷余额', () {
      expect(main, contains('const idleLimit = Duration(seconds: 210)'));
      expect(main, isNot(contains('Duration(seconds: 150)')));
      expect(main, contains('watchdogFired'));
      expect(main, contains('已主动断开（看门狗）'));
    });
    test('epoch 入口捕获 + 发前查，主页同步守卫', () {
      final genAt = api.indexOf('Future<Uint8List> generate({');
      final epochAt = api.indexOf('final epoch = _genEpoch;', genAt);
      // 读文件走 _encodeLocalImage（预检+缓存），代次须在其调用前捕获
      final readAt = api.indexOf('_encodeLocalImage(', genAt);
      expect(epochAt, greaterThan(genAt));
      expect(epochAt, lessThan(readAt), reason: '读文件前必须先捕获代次');
      expect(api, contains('读文件阶段取消在此拦截'));
      expect(main, contains('_genStarting = true;'));
      expect(main, contains('_genStarting = false;'));
    });
    test('落盘失败保留 bytes 只重试保存', () {
      expect(main, contains('_pendingGenSave = pending;'));
      expect(main, contains('重试保存（不重新生成）'));
      expect(main, contains('saveFailed: true'));
    });
  });

  group('P0-5 终帧与魔数', () {
    test('PNG/JPEG/WebP 魔数识别，HTML/JSON 拒绝', () {
      expect(hasImageMagic(pngBytes(64)), isTrue);
      expect(hasImageMagic(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2])),
          isTrue);
      expect(
          hasImageMagic(Uint8List.fromList(
              [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WEBP'.codeUnits])),
          isTrue);
      expect(hasImageMagic(Uint8List.fromList('<html>502</html>'.codeUnits)),
          isFalse);
      expect(hasImageMagic(Uint8List.fromList('{"error":1}'.codeUnits)),
          isFalse);
    });
    test('ZIP 失败/HTML 不当 PNG 返回', () {
      expect(
          () => extractFirstFromZip(
              Uint8List.fromList(List.filled(2048, 0x3C))),
          throwsA(isA<ApiException>()));
    });
    test('流式无终帧不把中间帧当成品（源码锁）', () {
      final api = File('lib/api.dart').readAsStringSync();
      expect(api, contains('if (!sawFinal || finalImage == null)'));
      expect(api, contains('未收到终帧'));
      expect(api, contains('if (isFinal) finalImage = image;'));
    });
  });

  group('P0-6 导出 ZIP 流式写', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('p0_zip_');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });
    test('多文件流式打包可被解包，中文名保留，进度回调', () async {
      final a = File('${dir.path}/甲.png');
      final b = File('${dir.path}/b.png');
      await a.writeAsBytes(pngBytes(5000));
      await b.writeAsBytes(pngBytes(3000));
      final out = File('${dir.path}/out.zip');
      final progress = <int>[];
      final count = await writeStoredZipStreaming([a.path, b.path], out,
          onProgress: (done, total) => progress.add(done));
      expect(count, 2);
      expect(progress, [1, 2]);
      final zip = await out.readAsBytes();
      expect(extractFirstFromZip(zip), pngBytes(5000));
      expect(utf8.decode(zip, allowMalformed: true), contains('甲.png'));
    });
    test('取消抛 ExportCancelledException', () async {
      final a = File('${dir.path}/a.png');
      await a.writeAsBytes(pngBytes(100000));
      final out = File('${dir.path}/out.zip');
      await expectLater(
        writeStoredZipStreaming([a.path], out, isCancelled: () => true),
        throwsA(isA<ExportCancelledException>()),
      );
    });
    test('不存在的文件跳过不崩', () async {
      final out = File('${dir.path}/out.zip');
      final count =
          await writeStoredZipStreaming(['${dir.path}/nope.png'], out);
      expect(count, 0);
      expect(await out.length(), 22); // 仅 EOCD
    });
  });

  group('P0-7 index.json 原子写 + bak + 损坏留档', () {
    late Directory dir;
    late File index;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('p0_index_');
      index = File('${dir.path}/index.json');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });
    test('tmp+rename，bak 保留上一版，无 tmp 残留', () async {
      await writeIndexAtomic(index, '{"v":1}');
      expect(await index.readAsString(), '{"v":1}');
      await writeIndexAtomic(index, '{"v":2}');
      expect(await index.readAsString(), '{"v":2}');
      expect(await File('${index.path}.bak').readAsString(), '{"v":1}');
      expect(await File('${index.path}.tmp').exists(), isFalse);
      final loaded = await loadIndexWithBackup(index);
      expect(loaded.data?['v'], 2);
      expect(loaded.recoveredFromBackup, isFalse);
    });
    test('主文件损坏回退 bak 并留档', () async {
      await writeIndexAtomic(index, '{"v":1}');
      await writeIndexAtomic(index, '{"v":2}');
      await index.writeAsString('{"v":2,"images":[截断');
      final loaded = await loadIndexWithBackup(index,
          now: DateTime.fromMillisecondsSinceEpoch(12345));
      expect(loaded.data?['v'], 1);
      expect(loaded.recoveredFromBackup, isTrue);
      expect(loaded.archivedCorruptPath, isNotNull);
      expect(await File(loaded.archivedCorruptPath!).exists(), isTrue);
    });
    test('主备都坏返回 null 但留档保留', () async {
      await index.writeAsString('not json');
      await File('${index.path}.bak').writeAsString('also bad');
      final loaded = await loadIndexWithBackup(index);
      expect(loaded.data, isNull);
      expect(loaded.archivedCorruptPath, isNotNull);
      expect(await File(loaded.archivedCorruptPath!).readAsString(),
          'not json');
    });
    test('主文件缺失时用 bak', () async {
      await File('${index.path}.bak').writeAsString('{"v":9}');
      final loaded = await loadIndexWithBackup(index);
      expect(loaded.data?['v'], 9);
      expect(loaded.recoveredFromBackup, isTrue);
    });
  });

  group('P0-8 预设 characters 数组往返', () {
    test('2 栏+停用+负面+位置+名+ucPreset 全量往返', () {
      final preset = PromptPreset(
        id: 'p1',
        name: '双人',
        prompt: '2girls',
        uc: 'lowres',
        characters: [
          CharSlotData(
              name: '凌霜',
              prompt: 'silver hair',
              uc: 'black hair',
              x: 0.25,
              y: 0.4),
          CharSlotData(
              name: '湛霁月',
              prompt: 'blue hair',
              uc: 'red hair',
              x: 0.75,
              y: 0.6,
              enabled: false),
          CharSlotData(), // 空栏也保留
        ],
        ucPreset: 'heavy',
        charAutoPosition: false,
      );
      final restored = PromptPreset.fromJson(
          jsonDecode(jsonEncode(preset.toJson())) as Map<String, dynamic>);
      expect(restored.characters.length, 3);
      expect(restored.characters[0].name, '凌霜');
      expect(restored.characters[0].uc, 'black hair');
      expect(restored.characters[0].x, 0.25);
      expect(restored.characters[1].enabled, isFalse);
      expect(restored.characters[1].y, 0.6);
      expect(restored.ucPreset, 'heavy');
      expect(restored.charAutoPosition, isFalse);
      // 旧字段 charPrompt 派生兼容，但应用走数组不拼一栏
      expect(restored.charPrompt, 'silver hair');
    });
    test('旧 charPrompt-only 预设兼容', () {
      final restored = PromptPreset.fromJson({
        'id': 'old',
        'name': '旧预设',
        'prompt': '1girl',
        'charPrompt': 'red eyes',
      });
      expect(restored.characters, isEmpty);
      expect(restored.charPrompt, 'red eyes');
      expect(migrateLegacyChar(restored.charPrompt).single.prompt, 'red eyes');
      // 再往返不丢
      final again = PromptPreset.fromJson(
          jsonDecode(jsonEncode(restored.toJson())) as Map<String, dynamic>);
      expect(again.charPrompt, 'red eyes');
    });
    test('fromCurrent 带 characters 与 params 里的 ucPreset', () {
      final preset = PromptPreset.fromCurrent(
        name: '当前',
        prompt: '1girl',
        characters: [CharSlotData(prompt: 'red eyes', uc: 'blue eyes')],
        params: {'ucPreset': 'light', 'charAutoPosition': true},
      );
      expect(preset.characters.single.uc, 'blue eyes');
      expect(preset.ucPreset, 'light');
      expect(preset.charAutoPosition, isTrue);
    });
    test('编辑角色文本后旧分栏作废，未改则保留', () {
      final preset = PromptPreset(
        id: 'p2',
        name: 'x',
        prompt: 'p',
        characters: [CharSlotData(prompt: 'a'), CharSlotData(prompt: 'b')],
      );
      expect(preset.copyWith(name: 'y').characters.length, 2);
      expect(preset.copyWith(charPrompt: preset.charPrompt).characters.length,
          2);
      final edited = preset.copyWith(charPrompt: 'edited');
      expect(edited.characters, isEmpty);
      expect(edited.charPrompt, 'edited');
    });
  });

  group('P0-9 workflow 合并（源码锁）', () {
    test('一份 workflow：签名+test+门禁+断言，docs 为指针', () {
      // CI 在 build_app/ 下跑 test，workflow 在仓库根；本地在根跑。
      // 从当前目录向上逐级找 .github/workflows/build-novelai.yml。
      File? wfFile;
      var dir = Directory.current.absolute;
      for (var i = 0; i < 5; i++) {
        final f = File('${dir.path}/.github/workflows/build-novelai.yml');
        if (f.existsSync()) {
          wfFile = f;
          break;
        }
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
      if (wfFile == null) {
        markTestSkipped('找不到 .github/workflows/build-novelai.yml');
        return;
      }
      final repoRoot = wfFile.parent.parent.parent.path;
      final wf = wfFile.readAsStringSync();
      expect(wf, contains('cp -r test build_app/test'));
      expect(wf, contains('rm -rf build_app/test'));
      expect(wf, contains('signing/keystore.enc'));
      expect(wf, contains('check_version.py'));
      expect(wf, contains('flutter analyze --fatal-infos'));
      // 附录4 P1-5/P1-6：钉版本/tag 门禁/arm64-only
      expect(wf, contains("flutter-version: '3.50.3'"));
      expect(wf, contains('actions/checkout@v4.2.2'));
      expect(wf, contains('subosito/flutter-action@v2.18.0'));
      expect(wf, contains('actions/upload-artifact@v4.6.0'));
      expect(wf, contains("tags: ['v*']"));
      expect(wf, contains('--target-platform android-arm64'));
      expect(wf, contains('cp pubspec.lock build_app/pubspec.lock'));
      expect(wf,
          contains('cp analysis_options.yaml build_app/analysis_options.yaml'));
      expect(wf, contains('flutter test'));
      expect(wf, contains('APP_VERSION'));
      expect(wf, contains('apksigner'));
      expect(wf, contains('Android Debug'));
      expect(wf, contains('versionName='));
      expect(wf, isNot(contains('flutter_launcher_icons')));
      expect(wf, isNot(contains('|| true')));
      final docs =
          File('$repoRoot/docs/build-workflow.yml').readAsStringSync();
      expect(docs, contains('.github/workflows/build-novelai.yml'));
      expect(docs, isNot(contains('jobs:')));
    });
  });
}
