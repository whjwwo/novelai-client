import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/upscale.dart';
import 'package:novelai_client/upscale_logic.dart';

void main() {
  group('checkUpscaleSize', () {
    test('832x1216 x4 ok', () {
      expect(checkUpscaleSize(832, 1216, 4).ok, isTrue);
    });
    test('already upscaled x4 blocked', () {
      expect(checkUpscaleSize(3328, 4864, 4).ok, isFalse);
    });
    test('side limit', () {
      expect(checkUpscaleSize(3000, 100, 4).ok, isFalse);
    });
    test('zero size', () {
      expect(checkUpscaleSize(0, 100, 2).ok, isFalse);
    });
  });
  group('format', () {
    test('png/jpeg/webp supported, gif not', () {
      expect(isUpscaleInputSupported([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0]), isTrue);
      expect(isUpscaleInputSupported([0xFF, 0xD8, 0xFF, 0]), isTrue);
      expect(isUpscaleInputSupported('GIF89a'.codeUnits), isFalse);
      expect(isUpscaleInputSupported([1, 2, 3]), isFalse);
    });
  });
  test('normalizePercent', () {
    expect(normalizePercent(-1), -1);
    expect(normalizePercent(0.5), 0.5);
    expect(normalizePercent(50), 0.5);
    expect(normalizePercent(null), -1);
  });
  test('estimate grows with scale', () {
    expect(estimateUpscaleSeconds(832, 1216, 4),
        greaterThan(estimateUpscaleSeconds(832, 1216, 2)));
  });
  test('output name unique-ish', () {
    expect(upscaleOutputName('sr', 123, 45), 'sr_123_19.png');
  });
  test('parse png size header', () {
    final b = List<int>.filled(24, 0);
    b.setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    b[18] = 0x03; b[19] = 0x40; // 832
    b[22] = 0x04; b[23] = 0xC0; // 1216
    expect(parseImageSizeHeader(b), (832, 1216));
  });

  test('estimate range ordered and model factor matters', () {
    final (lo, hi) = estimateUpscaleRange(832, 1216, 2);
    expect(hi, greaterThan(lo));
    final slow = estimateUpscaleRange(832, 1216, 4, speedFactor: 6);
    final fast = estimateUpscaleRange(832, 1216, 4);
    expect(slow.$1, greaterThan(fast.$1));
  });
  test('output mb grows with scale', () {
    expect(estimateOutputMb(832, 1216, 4),
        greaterThan(estimateOutputMb(832, 1216, 2)));
  });
  test('stage label human words', () {
    expect(upscaleStageLabel('推理'), '放大');
    expect(upscaleStageLabel('验证'), '检测');
    expect(upscaleStageLabel('擦除'), '擦除');
  });
  test('error hint targeted', () {
    expect(upscaleErrorHint('OOM', ''), contains('降低倍数'));
    expect(upscaleErrorHint('MODEL_MISSING', ''), contains('重新下载'));
    expect(upscaleErrorHint('', 'No space left'), contains('存储'));
  });
  test('span param blob rename whole word only', () {
    const param = 'Input in0 0 1 in0\nPixelShuffle up 1 1 x out0 0=2\n';
    final out = renameSpanParamBlobs(param);
    expect(out, contains('Input data 0 1 data'));
    expect(out, contains('x output'));
    expect(renameSpanParamBlobs('in0x xout0'), 'in0x xout0');
  });
  test('all model disk dirs recognized by realsr-ncnn', () {
    // 引擎按路径子串判定类型：models-DF2K / models-Real / models-ESRGAN，
    // 否则 unknown model dir type（beta.14/15 可选模型全栽）。
    for (final m in kUpscaleModels) {
      final ok = m.diskDirName.contains('models-DF2K') ||
          m.diskDirName.contains('models-Real') ||
          m.diskDirName.contains('models-ESRGAN');
      expect(ok, isTrue, reason: '${m.label} diskDir=${m.diskDirName}');
    }
  });
}
