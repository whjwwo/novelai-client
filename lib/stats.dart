import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'drag_select.dart';

import 'theme.dart';

const Color _kBlue = AppColors.blue;
const Color _kBlueDark = AppColors.blueDeep;
const Color _kInk = AppColors.ink;
const Color _kGray = AppColors.ink2;
const Color _kBg = AppColors.bg;
const Color _kCard = AppColors.fillSolid;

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
  int? _trendSel;
  bool _trendScrubbing = false;
  double _trendFingerX = 0;
  String? _heatSel;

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
    final buckets = <(String, int, int, int)>[]; // label, quota, paid, cost
    if (_range == 2) {
      for (var w = 11; w >= 0; w--) {
        final start = today.subtract(Duration(days: w * 7 + 6));
        final end = start.add(const Duration(days: 7));
        var q = 0, p = 0, c = 0;
        for (final r in records) {
          final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
          if (!d.isBefore(start) && d.isBefore(end)) {
            r.inQuota ? q++ : p++;
            c += r.costAnlas;
          }
        }
        buckets.add(('${start.month}/${start.day}', q, p, c));
      }
    } else {
      final days = _range == 0 ? 7 : 30;
      for (var i = days - 1; i >= 0; i--) {
        final day = today.subtract(Duration(days: i));
        var q = 0, p = 0, c = 0;
        for (final r in records) {
          final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
          if (d.year == day.year && d.month == day.month && d.day == day.day) {
            r.inQuota ? q++ : p++;
            c += r.costAnlas;
          }
        }
        buckets.add(('${day.month}/${day.day}', q, p, c));
      }
    }
    final maxBucket =
        buckets.fold<int>(1, (a, b) => (b.$2 + b.$3) > a ? (b.$2 + b.$3) : a);

    Map<String, int> dist(String Function(GenRecord) key) {
      final m = <String, int>{};
      for (final r in records) {
        m[key(r)] = (m[key(r)] ?? 0) + 1;
      }
      return m;
    }

    final modelDist = dist((r) => switch (r.model) {
          'nai-diffusion-5-full' => 'V5 Full',
          'nai-diffusion-5-curated' => 'V5 Curated',
          'nai-diffusion-4-5-full' => 'V4.5 Full',
          'nai-diffusion-4-5-curated' => 'V4.5 Curated',
          _ => r.model,
        });
    final featureDist = dist((r) => r.feature);

    // 亮点
    final dayCounts = <String, int>{};
    for (final r in widget.records) {
      final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
      final k = '${d.year}-${d.month}-${d.day}';
      dayCounts[k] = (dayCounts[k] ?? 0) + 1;
    }
    final singleMax = dayCounts.values.fold<int>(0, (a, b) => b > a ? b : a);
    var streak = 0;
    var cursor = today;
    while (
        dayCounts.containsKey('${cursor.year}-${cursor.month}-${cursor.day}')) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    final avgCost = total == 0 ? 0 : cost / total;

    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        title: const Text('历史生图统计',
            style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.36)),
        toolbarHeight: 56,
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
            LayoutBuilder(builder: (context, constraints) {
              final chartW = constraints.maxWidth;
              int indexAt(double dx) => (dx / (chartW / buckets.length))
                  .floor()
                  .clamp(0, buckets.length - 1);
              final sel = (_trendSel != null && _trendSel! < buckets.length)
                  ? _trendSel!
                  : null;
              return SizedBox(
                height: 162,
                child: Stack(clipBehavior: Clip.none, children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 130,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (d) => setState(() {
                        _trendSel = indexAt(d.localPosition.dx);
                        _trendFingerX = d.localPosition.dx;
                      }),
                      onLongPressStart: (d) => setState(() {
                        _trendScrubbing = true;
                        _trendSel = indexAt(d.localPosition.dx);
                        _trendFingerX = d.localPosition.dx;
                      }),
                      onLongPressMoveUpdate: (d) => setState(() {
                        _trendSel = indexAt(d.localPosition.dx);
                        _trendFingerX = d.localPosition.dx;
                      }),
                      onLongPressEnd: (_) =>
                          setState(() => _trendScrubbing = false),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var bi = 0; bi < buckets.length; bi++)
                            Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 1.5),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    if (buckets[bi].$2 + buckets[bi].$3 > 0)
                                      Text('${buckets[bi].$2 + buckets[bi].$3}',
                                          style: TextStyle(
                                              fontSize: 9,
                                              fontWeight: bi == sel
                                                  ? FontWeight.w700
                                                  : FontWeight.w400,
                                              color: bi == sel
                                                  ? _kBlueDark
                                                  : _kGray)),
                                    const SizedBox(height: 2),
                                    AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      height:
                                          92.0 * (buckets[bi].$3 / maxBucket),
                                      decoration: BoxDecoration(
                                        color: _kBlueDark.withOpacity(
                                            sel == null || bi == sel
                                                ? 1
                                                : 0.45),
                                        borderRadius:
                                            const BorderRadius.vertical(
                                                top: Radius.circular(3)),
                                      ),
                                    ),
                                    AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      height:
                                          92.0 * (buckets[bi].$2 / maxBucket),
                                      color: _kBlue.withOpacity(
                                          sel == null || bi == sel
                                              ? 0.35
                                              : 0.18),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(buckets[bi].$1,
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
                  ),
                  if (_trendScrubbing && sel != null)
                    Positioned(
                      top: 0,
                      left: (_trendFingerX - 62).clamp(0.0, chartW - 124),
                      child: IgnorePointer(
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0.9, end: 1),
                          duration: AppMotion.fast,
                          curve: AppMotion.fluidSpring,
                          builder: (context, scale, child) =>
                              Transform.scale(scale: scale, child: child),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Container(
                              width: 124,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(0.94),
                                borderRadius: BorderRadius.circular(14),
                                boxShadow: [
                                  BoxShadow(
                                    color: _kBlue.withOpacity(0.18),
                                    blurRadius: 16,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Text(
                                '${buckets[sel].$1} · ${buckets[sel].$2 + buckets[sel].$3} 张\n额度内 ${buckets[sel].$2} · −${buckets[sel].$4} Anlas',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: _kInk,
                                    height: 1.35),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ]),
              );
            }),
            if (_trendSel != null && _trendSel! < buckets.length)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                    '${buckets[_trendSel!].$1}：共 ${buckets[_trendSel!].$2 + buckets[_trendSel!].$3} 张 · 额度内 ${buckets[_trendSel!].$2} · 付费 ${buckets[_trendSel!].$3} · −${buckets[_trendSel!].$4} Anlas',
                    style: const TextStyle(fontSize: 12.5, color: _kBlueDark)),
              ),
            const SizedBox(height: 22),
            const Text('近 12 周',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
            const SizedBox(height: 4),
            const Text('点格子看当日', style: TextStyle(fontSize: 12, color: _kGray)),
            const SizedBox(height: 10),
            _heatmap(dayCounts, today),
            if (_heatSel != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_heatSel!,
                    style: const TextStyle(fontSize: 12.5, color: _kBlueDark)),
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

  Widget _heatmap(Map<String, int> dayCounts, DateTime today) {
    final maxDay = dayCounts.values.fold<int>(1, (a, b) => b > a ? b : a);
    // 12 列（周）x 7 行（星期），最后一列含今天
    final start = today.subtract(Duration(days: 12 * 7 - 1));
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withOpacity(0.70)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var w = 0; w < 12; w++)
            Expanded(
              child: Column(children: [
                for (var d = 0; d < 7; d++)
                  Builder(builder: (context) {
                    final day = start.add(Duration(days: w * 7 + d));
                    final key = '${day.year}-${day.month}-${day.day}';
                    final count = dayCounts[key] ?? 0;
                    final isToday = day == today;
                    return GestureDetector(
                      onTap: () => setState(
                          () => _heatSel = '${day.month}月${day.day}日：$count 张'),
                      child: Container(
                        height: 18,
                        margin: const EdgeInsets.all(1.5),
                        decoration: BoxDecoration(
                          color: count == 0
                              ? _kCard
                              : _kBlue
                                  .withOpacity(0.18 + 0.72 * count / maxDay),
                          borderRadius: BorderRadius.circular(4),
                          border: isToday
                              ? Border.all(color: _kBlueDark, width: 1.4)
                              : null,
                        ),
                      ),
                    );
                  }),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _statCard(String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.60),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withOpacity(0.70)),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0A000000), blurRadius: 10, offset: Offset(0, 2))
          ],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 11.5, color: _kGray)),
          const SizedBox(height: 4),
          Text(value,
              style: const TextStyle(
                  fontSize: 23,
                  height: 1.3,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.69,
                  color: _kInk,
                  fontFeatures: [FontFeature.tabularFigures()])),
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
          minHeight: 8,
          backgroundColor: const Color(0x29787880),
          color: _kBlue,
          borderRadius: BorderRadius.circular(99),
        ),
        const SizedBox(height: 10),
      ],
    ]);
  }
}
