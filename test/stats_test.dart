import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/stats.dart';

GenRecord rec({
  int cost = 0,
  bool inQuota = true,
  String feature = '文生图',
  String? accountId,
}) =>
    GenRecord(
      createdAt: 1700000000000,
      model: 'nai-diffusion-5-full',
      costAnlas: cost,
      inQuota: inQuota,
      feature: feature,
      accountId: accountId,
    );

void main() {
  group('GenRecord accountId', () {
    test('JSON 往返保留 accountId', () {
      final r = rec(accountId: 'acc-1');
      expect(GenRecord.fromJson(r.toJson()).accountId, 'acc-1');
    });

    test('旧记录缺 accountId 字段 -> null，不报错', () {
      final r = GenRecord.fromJson({
        'createdAt': 1700000000000,
        'model': 'nai-diffusion-5-full',
        'costAnlas': 5,
        'inQuota': true,
        'feature': '精确参考',
      });
      expect(r.accountId, isNull);
      expect(r.costAnlas, 5);
    });

    test('accountId 为 null/空串 -> null', () {
      expect(rec().toJson()['accountId'], isNull);
      expect(
          GenRecord.fromJson({'accountId': ''}).accountId, isNull);
      expect(
          GenRecord.fromJson({'accountId': null}).accountId, isNull);
    });
  });

  group('preciseRefCostOf 消耗拆分推导', () {
    test('额度内：消耗全部是精确参考', () {
      expect(preciseRefCostOf(rec(cost: 85, feature: '精确参考')), 85);
      expect(preciseRefCostOf(rec(cost: 0)), 0);
    });

    test('超额度精确参考：18 生成 + 5×张数，只拆超出部分', () {
      expect(
          preciseRefCostOf(
              rec(cost: 28, inQuota: false, feature: '精确参考')),
          10);
      expect(
          preciseRefCostOf(
              rec(cost: 18, inQuota: false, feature: '精确参考')),
          0);
    });

    test('超额度非精确参考 / 拆不净：计 0，落入超额度侧', () {
      expect(
          preciseRefCostOf(rec(cost: 18, inQuota: false, feature: '局部重绘')),
          0);
      expect(
          preciseRefCostOf(
              rec(cost: 20, inQuota: false, feature: '精确参考')),
          0);
    });
  });

  group('heatmapLevel 分档 1/10/50/100/200+', () {
    test('阈值边界', () {
      expect(heatmapLevel(0), 0);
      expect(heatmapLevel(1), 1);
      expect(heatmapLevel(9), 1);
      expect(heatmapLevel(10), 2);
      expect(heatmapLevel(49), 2);
      expect(heatmapLevel(50), 3);
      expect(heatmapLevel(99), 3);
      expect(heatmapLevel(100), 4);
      expect(heatmapLevel(199), 4);
      expect(heatmapLevel(200), 5);
      expect(heatmapLevel(337), 5);
    });
  });
}
