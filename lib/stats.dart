import 'package:flutter/material.dart';

import 'drag_select.dart';

const Color _kBlue = Color(0xFF0071E3);
const Color _kBlueDark = Color(0xFF0066CC);
const Color _kInk = Color(0xFF1D1D1F);
const Color _kGray = Color(0xFF86868B);
const Color _kBg = Color(0xFFFBFBFD);
const Color _kCard = Color(0xFFF5F5F7);

/// 一次生成记录（本地统计数据源，与账户今日数同源）。
class GenRecord {
  final int createdAt;
  final String model;
  final int costAnlas; // 估算，额度内为 0
  final bool inQuota;
  final String feature; // 文生图 / 图生图 / 精确参考
  const GenRecord({
    required this.createdAt,
    required this.model,
    required this.costAnlas,
    required this.inQuota,
    required this.feature,
  });
  Map<String, dynamic> toJson() => {
        'createdAt': createdAt,
        'model': model,
        'costAnlas': costAnlas,
        'inQuota': inQuota,
        'feature': feature,
      };
  factory GenRecord.fromJson(Map<String, dynamic> j) => GenRecord(
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        model: (j['model'] ?? '') as String,
        costAnlas: (j['costAnlas'] as num?)?.toInt() ?? 0,
        inQuota: j['inQuota'] == true,
        feature: (j['feature'] ?? '文生图') as String,
      );
}

class StatsPage extends StatefulWidget {
  final List<GenRecord> records;
  final int favoriteCount;
  final int imageCount;
  const StatsPage({
    super.key,
    required this.records,
    required this.favoriteCount,
    required this.imageCount,
  });
  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  int _range = 1; // 0=7天 1=30天 2=全部

  List<GenRecord> get _filtered {
    if (_range == 2) return widget.records;
    final days = _range == 0 ? 7 : 30;
    final cutoff =
        DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
    return widget.records.where((r) => r.createdAt >= cutoff).toList();
  }

  @override
  Widget build(BuildContext context) {
    final records = _filtered;
    final total = records.length;
    final cost = records.fold<int>(0, (a, r) => a + r.costAnlas);
    final inQuota = records.where((r) => r.inQuota).length;
    final quotaShare = total == 0 ? 0 : inQuota / total;
    final favRate =
        widget.imageCount == 0 ? 0 : widget.favoriteCount / widget.imageCount;

    // 趋势：7/30 天按日，全部按周
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final buckets = <(String, int, int)>[]; // label, quota, paid
    if (_range == 2) {
      for (var w = 11; w >= 0; w--) {
        final start = today.subtract(Duration(days: w * 7 + 6));
        final end = start.add(const Duration(days: 7));
        var q = 0, p = 0;
        for (final r in records) {
          final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
          if (!d.isBefore(start) && d.isBefore(end)) {
            r.inQuota ? q++ : p++;
          }
        }
        buckets.add(('${start.month}/${start.day}', q, p));
      }
    } else {
      final days = _range == 0 ? 7 : 30;
      for (var i = days - 1; i >= 0; i--) {
        final day = today.subtract(Duration(days: i));
        var q = 0, p = 0;
        for (final r in records) {
          final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
          if (d.year == day.year && d.month == day.month && d.day == day.day) {
            r.inQuota ? q++ : p++;
          }
        }
        buckets.add(('${day.month}/${day.day}', q, p));
      }
    }
    final maxBucket = buckets.fold<int>(
        1, (a, b) => (b.$2 + b.$3) > a ? (b.$2 + b.$3) : a);

    Map<String, int> dist(String Function(GenRecord) key) {
      final m = <String, int>{};
      for (final r in records) {
        m[key(r)] = (m[key(r)] ?? 0) + 1;
      }
      return m;
    }

    final modelDist = dist((r) => r.model.replaceAll('nai-diffusion-', ''));
    final featureDist = dist((r) => r.feature);

    // 亮点
    final dayCounts = <String, int>{};
    for (final r in widget.records) {
      final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
      final k = '${d.year}-${d.month}-${d.day}';
      dayCounts[k] = (dayCounts[k] ?? 0) + 1;
    }
    final singleMax =
        dayCounts.values.fold<int>(0, (a, b) => b > a ? b : a);
    var streak = 0;
    var cursor = today;
    while (dayCounts.containsKey('${cursor.year}-${cursor.month}-${cursor.day}')) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    final avgCost = total == 0 ? 0 : cost / total;

    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        title: const Text('历史生图统计'),
        backgroundColor: _kBg,
        elevation: 0,
        foregroundColor: _kInk,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          DragSegmented<int>(
            items: const [(0, '7天'), (1, '30天'), (2, '全部')],
            selected: _range,
            onChanged: (v) => setState(() => _range = v),
          ),
          const SizedBox(height: 16),
          if (total == 0)
            const Padding(
              padding: EdgeInsets.only(top: 60),
              child: Text('这个范围还没有生成记录\n去生成第一张吧',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: _kGray, height: 1.6)),
            )
          else ...[
            Row(children: [
              _statCard('总生成', '$total 张'),
              const SizedBox(width: 10),
              _statCard('总消耗', '$cost Anlas'),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              _statCard('额度内占比', '${(quotaShare * 100).toStringAsFixed(0)}%'),
              const SizedBox(width: 10),
              _statCard('收藏率', '${(favRate * 100).toStringAsFixed(0)}%'),
            ]),
            const SizedBox(height: 20),
            Text(_range == 2 ? '趋势（按周）' : '趋势（按日）',
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
            const SizedBox(height: 4),
            const Text('浅蓝为额度内，深蓝为付费',
                style: TextStyle(fontSize: 12, color: _kGray)),
            const SizedBox(height: 10),
            SizedBox(
              height: 130,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final b in buckets)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1.5),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (b.$2 + b.$3 > 0)
                              Text('${b.$2 + b.$3}',
                                  style: const TextStyle(
                                      fontSize: 9, color: _kGray)),
                            const SizedBox(height: 2),
                            Container(
                              height: 92.0 * (b.$3 / maxBucket),
                              decoration: BoxDecoration(
                                color: _kBlueDark,
                                borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(3)),
                              ),
                            ),
                            Container(
                              height: 92.0 * (b.$2 / maxBucket),
                              color: _kBlue.withOpacity(0.35),
                            ),
                            const SizedBox(height: 4),
                            Text(b.$1,
                                style: const TextStyle(
                                    fontSize: 8.5, color: _kGray),
                                maxLines: 1,
                                overflow: TextOverflow.clip),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            _distSection('模型分布', modelDist, total),
            const SizedBox(height: 18),
            _distSection('功能分布', featureDist, total),
            const SizedBox(height: 22),
            const Text('记录亮点',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
            const SizedBox(height: 10),
            Row(children: [
              _statCard('连续生成', '$streak 天'),
              const SizedBox(width: 10),
              _statCard('单日最高', '$singleMax 张'),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              _statCard('平均每张', '${avgCost.toStringAsFixed(1)} Anlas'),
              const SizedBox(width: 10),
              _statCard('精确参考', '${featureDist['精确参考'] ?? 0} 次'),
            ]),
          ],
        ],
      ),
    );
  }

  Widget _statCard(String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.black.withOpacity(0.05)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 12, color: _kGray)),
          const SizedBox(height: 4),
          Text(value,
              style: const TextStyle(
                  fontSize: 19, fontWeight: FontWeight.w700, color: _kInk)),
        ]),
      ),
    );
  }

  Widget _distSection(String title, Map<String, int> dist, int total) {
    final entries = dist.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title,
          style: const TextStyle(
              fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
      const SizedBox(height: 10),
      for (final e in entries) ...[
        Row(children: [
          Expanded(
              child: Text(e.key,
                  style: const TextStyle(fontSize: 13, color: _kInk))),
          Text('${e.value} · ${(e.value / total * 100).toStringAsFixed(0)}%',
              style: const TextStyle(fontSize: 12, color: _kGray)),
        ]),
        const SizedBox(height: 4),
        LinearProgressIndicator(
          value: total == 0 ? 0 : e.value / total,
          minHeight: 7,
          backgroundColor: _kCard,
          color: _kBlue,
          borderRadius: BorderRadius.circular(4),
        ),
        const SizedBox(height: 10),
      ],
    ]);
  }
}
