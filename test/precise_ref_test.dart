import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/refs.dart';

void main() {
  group('PreciseRef 精确参考审计 P0+P1', () {
    test('四种类型都有适用说明且互不相同', () {
      final hints = {
        for (final t in ['character', 'style', 'character&style', 'costume'])
          PreciseRef(path: 'a.png', type: t).typeHint,
      };
      expect(hints.length, 4);
      expect(hints.every((h) => h.isNotEmpty), isTrue);
    });

    test('复制配置到全部：只复制类型/强度等，不动路径与启用开关', () {
      final src = PreciseRef(
          path: 'a.png',
          type: 'costume',
          strength: 0.7,
          fidelity: 0.5,
          preferOutfit: true,
          enabled: false);
      final dst = PreciseRef(path: 'b.png', enabled: true);
      dst.copyConfigFrom(src);
      expect(dst.path, 'b.png');
      expect(dst.enabled, isTrue);
      expect(dst.type, 'costume');
      expect(dst.strength, 0.7);
      expect(dst.fidelity, 0.5);
      expect(dst.preferOutfit, isTrue);
    });
  });
}
