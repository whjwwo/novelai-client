import 'package:flutter/material.dart';

import 'drag_select.dart';

import 'theme.dart';

Color get _kBlue => AppColors.blue; // getter：随深浅色板切换，不快照
Color get _kBlueDark => AppColors.blueDeep; // getter：随深浅色板切换，不快照
Color get _kInk => AppColors.ink; // getter：随深浅色板切换，不快照
Color get _kGray => AppColors.ink2; // getter：随深浅色板切换，不快照
Color get _kBg => AppColors.bg; // getter：随深浅色板切换，不快照
Color get _kCard => AppColors.fillSolid; // getter：随深浅色板切换，不快照

class GenRecord {
  final int createdAt;
  final String model;
  final int costAnlas; // 估算，额度内为 0
  final bool inQuota;
  final String feature; // 文生图 / 图生图 / 精确参考
  // 生成时所属账号 id；旧记录无此字段为 null（未知账号）。
  // main.dart 尚未写入，统计页暂按全部账号合计呈现。
  final String? accountId;
  const GenRecord({
    required this.createdAt,
    required this.model,
    required this.costAnlas,
    required this.inQuota,
    required this.feature,
    this.accountId,
  });
  Map<String, dynamic> toJson() => {
        'createdAt': createdAt,
        'model': model,
        'costAnlas': costAnlas,
        'inQuota': inQuota,
        'feature': feature,
        'accountId': accountId,
      };
  factory GenRecord.fromJson(Map<String, dynamic> j) => GenRecord(
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        model: (j['model'] ?? '') as String,
        costAnlas: (j['costAnlas'] as num?)?.toInt() ?? 0,
        inQuota: j['inQuota'] == true,
        feature: (j['feature'] ?? '文生图') as String,
        // 旧记录缺字段 -> null；空串也视为未知。
        accountId: () {
          final v = j['accountId'];
          if (v == null) return null;
          final s = v.toString();
          return s.isEmpty ? null : s;
        }(),
      );
}

/// 从现有字段推导一条记录里「精确参考」占的 Anlas（其余计超额度）。
/// 依据 main.dart 费用口径：额度内生成 0、超额度生成 18、精确参考每张 5，
/// 三者相加写入 costAnlas，且精确参考不改变 inQuota。
/// - 额度内：costAnlas 全部来自精确参考；
/// - 超额度且 feature=精确参考：costAnlas = 18 + 5×参考张数，超出 18 的部分
///   若为 5 的倍数即精确参考部分；
/// - 其余（图生图/局部重绘等）：无法从字段拆出可能混入的精确参考，计 0，
///   该部分会落入「超额度」一侧（图生图时 feature 也会被图生图覆盖）。
int preciseRefCostOf(GenRecord r) {
  if (r.costAnlas <= 0) return 0;
  if (r.inQuota) return r.costAnlas;
  if (r.feature == '精确参考' &&
      r.costAnlas > 18 &&
      (r.costAnlas - 18) % 5 == 0) {
    return r.costAnlas - 18;
  }
  return 0;
}

/// 热力图色阶分档：0 张=0，1–9=1，10–49=2，50–99=3，100–199=4，200+=5。
/// 不再以单日最高为满格，避免峰值日把其它日子压到近乎无色。
int heatmapLevel(int count) {
  if (count <= 0) return 0;
  if (count < 10) return 1;
  if (count < 50) return 2;
  if (count < 100) return 3;
  if (count < 200) return 4;
  return 5;
}

class StatsPage extends StatefulWidget {
  final List<GenRecord> records;
  final int favoriteCount;
  final int imageCount;
  // 账号口径标注。默认全部账号合计；若调用方日后按账号过滤 records，
  // 可传入账号名（如「账号 1」）覆盖标注，无需改现有调用。
  final String accountScopeLabel;
  const StatsPage({
    super.key,
    required this.records,
    required this.favoriteCount,
    required this.imageCount,
    this.accountScopeLabel = '全部账号合计',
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
  String? _heatSelKey;

  String get _rangeLabel => switch (_range) {
        0 => '近7天',
        1 => '近30天',
        _ => '全部时间',
      };

  List<GenRecord> get _filtered {
    if (_range == 2) return widget.records;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = _range == 0 ? 7 : 30;
    // 按自然日切分，与趋势图分桶对齐（今天往前共 days 天）。
    final cutoff = today
        .subtract(Duration(days: days - 1))
        .millisecondsSinceEpoch;
    return widget.records.where((r) => r.createdAt >= cutoff).toList();
  }

  static String _md(DateTime d) => '${d.month}月${d.day}日';
  static String _mdSlash(DateTime d) => '${d.month}/${d.day}';

  @override
  Widget build(BuildContext context) {
    final records = _filtered;
    final total = records.length;
    final cost = records.fold<int>(0, (a, r) => a + r.costAnlas);
    // 消耗拆分：精确参考（推导，见 preciseRefCostOf）/ 超额度，两项之和=总消耗。
    final preciseCost =
        records.fold<int>(0, (a, r) => a + preciseRefCostOf(r));
    final overQuotaCost = cost - preciseCost;
    final inQuota = records.where((r) => r.inQuota).length;
    final quotaShare = total == 0 ? 0 : inQuota / total;
    final favRate =
        widget.imageCount == 0 ? 0 : widget.favoriteCount / widget.imageCount;
    final paidCount = records.where((r) => r.costAnlas > 0).length;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    // 记录起始日（全部记录，忽略 createdAt=0 的异常旧数据）
    DateTime? firstDay;
    for (final r in widget.records) {
      if (r.createdAt <= 0) continue;
      final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
      final day = DateTime(d.year, d.month, d.day);
      if (firstDay == null || day.isBefore(firstDay)) firstDay = day;
    }

    // 范围日期副标 + 环比（7/30 天与紧邻的前一周期比）
    final String rangeDates;
    String? prevCompare;
    if (_range == 2) {
      rangeDates =
          firstDay == null ? '暂无记录' : '${_md(firstDay)} – ${_md(today)}';
    } else {
      final days = _range == 0 ? 7 : 30;
      final start = today.subtract(Duration(days: days - 1));
      rangeDates = '${_md(start)} – ${_md(today)}';
      final prevStart = start.subtract(Duration(days: days));
      final prevCount = widget.records.where((r) {
        final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
        final day = DateTime(d.year, d.month, d.day);
        return !day.isBefore(prevStart) && day.isBefore(start);
      }).length;
      final diff = total - prevCount;
      prevCompare = diff == 0
          ? '与前$days天持平'
          : '较前$days天 ${diff > 0 ? '+' : ''}$diff 张';
    }

    // 趋势：7/30 天按日，全部按周（周一对齐、按首条记录裁剪、最多近 12 周）。
    final int bucketCount;
    final int bucketDays;
    final DateTime rangeStart;
    var trendScope = _rangeLabel;
    if (_range == 2) {
      bucketDays = 7;
      final thisMonday = today.subtract(Duration(days: today.weekday - 1));
      var weeks = 1;
      if (firstDay != null) {
        final firstMonday =
            firstDay.subtract(Duration(days: firstDay.weekday - 1));
        weeks = thisMonday.difference(firstMonday).inDays ~/ 7 + 1;
      }
      bucketCount = weeks.clamp(1, 12);
      rangeStart = thisMonday.subtract(Duration(days: (bucketCount - 1) * 7));
      if (weeks > 12) trendScope = '近12周';
    } else {
      bucketDays = 1;
      bucketCount = _range == 0 ? 7 : 30;
      rangeStart = today.subtract(Duration(days: bucketCount - 1));
    }
    final qArr = List<int>.filled(bucketCount, 0);
    final pArr = List<int>.filled(bucketCount, 0);
    final cArr = List<int>.filled(bucketCount, 0);
    for (final r in records) {
      final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
      final day = DateTime(d.year, d.month, d.day);
      final idx = day.difference(rangeStart).inDays ~/ bucketDays;
      if (idx < 0 || idx >= bucketCount) continue;
      if (r.inQuota) {
        qArr[idx]++;
      } else {
        pArr[idx]++;
      }
      cArr[idx] += r.costAnlas;
    }
    // (桶起始日, 额度内张数, 付费张数, 消耗)
    final buckets = <(DateTime, int, int, int)>[
      for (var i = 0; i < bucketCount; i++)
        (
          rangeStart.add(Duration(days: i * bucketDays)),
          qArr[i],
          pArr[i],
          cArr[i],
        )
    ];
    final maxBucket =
        buckets.fold<int>(1, (a, b) => (b.$2 + b.$3) > a ? (b.$2 + b.$3) : a);
    var peakIdx = 0;
    for (var i = 1; i < buckets.length; i++) {
      if (buckets[i].$2 + buckets[i].$3 >
          buckets[peakIdx].$2 + buckets[peakIdx].$3) {
        peakIdx = i;
      }
    }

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

    // 亮点（全部记录口径，与范围无关，标题/副标明示）
    final dayCounts = <String, int>{};
    final weekdayCounts = List<int>.filled(8, 0); // 1=周一 … 7=周日
    for (final r in widget.records) {
      final d = DateTime.fromMillisecondsSinceEpoch(r.createdAt);
      final k = '${d.year}-${d.month}-${d.day}';
      dayCounts[k] = (dayCounts[k] ?? 0) + 1;
      weekdayCounts[d.weekday]++;
    }
    var singleMax = 0;
    String? singleMaxDay;
    dayCounts.forEach((k, v) {
      if (v > singleMax) {
        singleMax = v;
        singleMaxDay = k;
      }
    });
    final singleMaxLabel = () {
      if (singleMaxDay == null) return '全部时间';
      final p = singleMaxDay!.split('-');
      return '全部时间 · ${p[1]}月${p[2]}日';
    }();
    // 连续生成：今天还没生成时从昨天起算，不直接归零。
    var streak = 0;
    var cursor = today;
    var streakUntil = '今天';
    if (!dayCounts
        .containsKey('${cursor.year}-${cursor.month}-${cursor.day}')) {
      cursor = cursor.subtract(const Duration(days: 1));
      streakUntil = '昨天';
    }
    while (
        dayCounts.containsKey('${cursor.year}-${cursor.month}-${cursor.day}')) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    var bestWeekday = 1;
    for (var i = 2; i <= 7; i++) {
      if (weekdayCounts[i] > weekdayCounts[bestWeekday]) bestWeekday = i;
    }
    const weekdayNames = ['', '一', '二', '三', '四', '五', '六', '日'];
    final paidAvg = paidCount == 0 ? 0 : cost / paidCount;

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
            onChanged: (v) => setState(() {
              _range = v;
              _trendSel = null; // 桶含义随范围变，清掉旧选中
              _trendScrubbing = false;
            }),
          ),
          const SizedBox(height: 10),
          // 口径行：范围 + 日期 + 记录起始 + 账号口径，解释「切范围数字不变」
          Text(
            '$_rangeLabel · $rangeDates'
            '${firstDay == null ? '' : ' · 记录始于${_md(firstDay)}'}'
            ' · ${widget.accountScopeLabel}',
            style: TextStyle(fontSize: 12, color: _kGray),
          ),
          const SizedBox(height: 12),
          if (total == 0)
            Padding(
              padding: EdgeInsets.only(top: 60),
              child: Text('这个范围还没有生成记录\n去生成第一张吧',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: _kGray, height: 1.6)),
            )
          else ...[
            Row(children: [
              _statCard('总生成', '$total 张',
                  sub: prevCompare ??
                      (firstDay == null
                          ? _rangeLabel
                          : '记录始于${_md(firstDay)}')),
              const SizedBox(width: 10),
              _statCard('总消耗', '$cost Anlas',
                  sub: '精确参考 $preciseCost · 超额度 $overQuotaCost'),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              _statCard('生成额度内占比',
                  '${(quotaShare * 100).toStringAsFixed(0)}%',
                  sub: '$inQuota/$total 张生成在额度内'),
              const SizedBox(width: 10),
              _statCard('收藏率', '${(favRate * 100).toStringAsFixed(0)}%',
                  sub:
                      '当前画廊 ${widget.favoriteCount}/${widget.imageCount} 张'),
            ]),
            const SizedBox(height: 20),
            Text('${_range == 2 ? '趋势（按周）' : '趋势（按日）'} · $trendScope',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
            const SizedBox(height: 4),
            Text(
                '浅蓝为额度内，深蓝为付费 · ${_range == 2 ? '点柱看当周，长按滑动查看' : '点柱看当日，长按滑动查看'}',
                style: TextStyle(fontSize: 12, color: _kGray)),
            // 读数行固定预留：默认显示峰值，点选后显示选中桶，不顶动布局
            SizedBox(
              height: 22,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _trendReadout(buckets, peakIdx),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _kBlueDark),
                ),
              ),
            ),
            Semantics(
              container: true,
              label: '趋势图，$trendScope共 $total 张，'
                  '峰值 ${_md(buckets[peakIdx].$1)}'
                  '${_range == 2 ? '当周' : ''} '
                  '${buckets[peakIdx].$2 + buckets[peakIdx].$3} 张',
              child: LayoutBuilder(builder: (context, constraints) {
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
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 1.5),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      // 数值行固定高度；只标峰值/选中/首尾
                                      // （7 天与周数少时全标），溢出到邻桶
                                      // 也不竖排、不裁字。
                                      SizedBox(
                                        height: 16,
                                        child: _showBucketValue(
                                                bi, buckets, peakIdx, sel)
                                            ? OverflowBox(
                                                maxWidth: 44,
                                                alignment: bi == 0
                                                    ? Alignment.centerLeft
                                                    : bi == buckets.length - 1
                                                        ? Alignment.centerRight
                                                        : Alignment.center,
                                                child: Text(
                                                    '${buckets[bi].$2 + buckets[bi].$3}',
                                                    maxLines: 1,
                                                    softWrap: false,
                                                    style: TextStyle(
                                                        fontSize: 10.5,
                                                        fontWeight:
                                                            bi == sel ||
                                                                    bi ==
                                                                        peakIdx
                                                                ? FontWeight
                                                                    .w700
                                                                : FontWeight
                                                                    .w400,
                                                        color: bi == sel
                                                            ? _kBlueDark
                                                            : _kGray)),
                                              )
                                            : null,
                                      ),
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
                                      // 日期行固定高度；稀疏标注，见
                                      // _bucketDateLabel。
                                      SizedBox(
                                        height: 16,
                                        child: () {
                                          final label =
                                              _bucketDateLabel(bi, buckets);
                                          if (label == null) return null;
                                          return OverflowBox(
                                            maxWidth: 48,
                                            alignment: bi == 0
                                                ? Alignment.centerLeft
                                                : bi == buckets.length - 1
                                                    ? Alignment.centerRight
                                                    : Alignment.center,
                                            child: Text(label,
                                                maxLines: 1,
                                                softWrap: false,
                                                style: TextStyle(
                                                    fontSize: 10.5,
                                                    color: _kGray)),
                                          );
                                        }(),
                                      ),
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
                              borderRadius:
                                  BorderRadius.circular(AppRadius.lg),
                              child: Container(
                                width: 124,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  color: AppColors.frosted,
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.lg),
                                  boxShadow: [
                                    BoxShadow(
                                      color: _kBlue.withOpacity(0.18),
                                      blurRadius: 16,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                                child: Text(
                                  '${_bucketName(buckets[sel].$1)} · ${buckets[sel].$2 + buckets[sel].$3} 张\n额度内 ${buckets[sel].$2} · −${buckets[sel].$4} Anlas',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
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
            ),
            const SizedBox(height: 22),
            Text('近 12 周热力图 · 全部记录',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
            const SizedBox(height: 4),
            Text('不随上方范围切换 · 点格子看当日',
                style: TextStyle(fontSize: 12, color: _kGray)),
            // 读数行固定预留，点选不顶动布局
            SizedBox(
              height: 22,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _heatSel ??
                      '今天 ${_md(today)}：${dayCounts['${today.year}-${today.month}-${today.day}'] ?? 0} 张',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _kBlueDark),
                ),
              ),
            ),
            _heatmap(dayCounts, today),
            const SizedBox(height: 22),
            _distSection('模型分布', modelDist, total),
            const SizedBox(height: 18),
            _distSection('功能分布', featureDist, total),
            const SizedBox(height: 22),
            Text('记录亮点 · 全部时间',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
            const SizedBox(height: 10),
            Row(children: [
              _statCard('连续生成', '$streak 天',
                  sub: '全部时间 · 截至$streakUntil'),
              const SizedBox(width: 10),
              _statCard('单日最高', '$singleMax 张', sub: singleMaxLabel),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              _statCard(
                  '付费张均价',
                  paidCount == 0
                      ? '—'
                      : '${paidAvg.toStringAsFixed(1)} Anlas',
                  sub: paidCount == 0
                      ? '$_rangeLabel · 无付费张'
                      : '$_rangeLabel · $paidCount 张付费'),
              const SizedBox(width: 10),
              _statCard('最活跃星期', '周${weekdayNames[bestWeekday]}',
                  sub: '全部时间 · 共 ${weekdayCounts[bestWeekday]} 张'),
            ]),
            const SizedBox(height: 18),
            Text(
              '口径说明：统计仅含本机记录功能上线后的生成，画廊旧图不计；'
              '删图不删记录，收藏率按当前画廊计算。'
              '精确参考每张 5 Anlas、生成在额度内时仍计入总消耗。'
              '${widget.accountScopeLabel == '全部账号合计' ? '旧记录未标注账号，本页按全部账号合计。' : ''}',
              style: TextStyle(fontSize: 11, color: _kGray, height: 1.5),
            ),
          ],
        ],
      ),
    );
  }

  String _bucketName(DateTime d) =>
      _range == 2 ? '${_md(d)}当周' : _md(d);

  /// 图上方固定读数行：未选中显示峰值，选中显示该桶明细。
  String _trendReadout(
      List<(DateTime, int, int, int)> buckets, int peakIdx) {
    final sel = (_trendSel != null && _trendSel! < buckets.length)
        ? _trendSel!
        : null;
    if (sel == null) {
      final b = buckets[peakIdx];
      return '峰值 ${_bucketName(b.$1)} · ${b.$2 + b.$3} 张';
    }
    final b = buckets[sel];
    return '${_bucketName(b.$1)}：共 ${b.$2 + b.$3} 张 · 额度内 ${b.$2} · '
        '付费 ${b.$3} · −${b.$4} Anlas';
  }

  /// 柱顶数值是否标注：7 天全标；30 天只标峰值/选中/首尾；
  /// 按周周数 ≤6 全标，否则同 30 天规则。零值不标。
  bool _showBucketValue(int bi, List<(DateTime, int, int, int)> buckets,
      int peakIdx, int? sel) {
    if (buckets[bi].$2 + buckets[bi].$3 == 0) return false;
    if (_range == 0) return true;
    if (_range == 2 && buckets.length <= 6) return true;
    return bi == peakIdx ||
        bi == sel ||
        bi == 0 ||
        bi == buckets.length - 1;
  }

  /// 桶底日期标注（null=不标）：7 天每天 M/d；30 天每 5 天 + 末日；
  /// 按周周数 ≤6 每周 M/d，否则只在月份变化处标「M月」。
  String? _bucketDateLabel(
      int bi, List<(DateTime, int, int, int)> buckets) {
    final d = buckets[bi].$1;
    if (_range == 0) return _mdSlash(d);
    if (_range == 1) {
      return (bi % 5 == 0 || bi == buckets.length - 1) ? _mdSlash(d) : null;
    }
    if (buckets.length <= 6) return _mdSlash(d);
    if (bi == 0 || buckets[bi - 1].$1.month != d.month) return '${d.month}月';
    return null;
  }

  Widget _heatmap(Map<String, int> dayCounts, DateTime today) {
    // 周一对齐：最后一列为本周（周一至周日），共 12 列。
    final thisMonday = today.subtract(Duration(days: today.weekday - 1));
    final startMonday = thisMonday.subtract(const Duration(days: 11 * 7));
    const rowPitch = 24.0; // 格高 21 + 上下各 1.5 间距，点选区含间距
    const labelW = 18.0;
    const levelOpacity = [0.18, 0.38, 0.58, 0.78, 1.0];
    Color cellColor(int count) => count == 0
        ? _kCard
        : _kBlue.withOpacity(levelOpacity[heatmapLevel(count) - 1]);

    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(color: AppColors.frostedBorder),
      ),
      child: Column(children: [
        // 顶部月份标：月份变化的列标「M月」
        Row(children: [
          const SizedBox(width: labelW),
          for (var w = 0; w < 12; w++)
            Expanded(
              child: SizedBox(
                height: 16,
                child: () {
                  final monday = startMonday.add(Duration(days: w * 7));
                  final prev = startMonday.add(Duration(days: (w - 1) * 7));
                  if (w > 0 && prev.month == monday.month) return null;
                  return OverflowBox(
                    maxWidth: 40,
                    alignment: Alignment.centerLeft,
                    child: Text('${monday.month}月',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(fontSize: 10.5, color: _kGray)),
                  );
                }(),
              ),
            ),
        ]),
        const SizedBox(height: 2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 左侧星期标：一 / 三 / 五
            SizedBox(
              width: labelW,
              child: Column(children: [
                for (var d = 0; d < 7; d++)
                  SizedBox(
                    height: rowPitch,
                    child: Center(
                      child: Text(
                        switch (d) { 0 => '一', 2 => '三', 4 => '五', _ => '' },
                        style: TextStyle(fontSize: 10.5, color: _kGray),
                      ),
                    ),
                  ),
              ]),
            ),
            for (var w = 0; w < 12; w++)
              Expanded(
                child: Column(children: [
                  for (var d = 0; d < 7; d++)
                    Builder(builder: (context) {
                      final day = startMonday.add(Duration(days: w * 7 + d));
                      final key = '${day.year}-${day.month}-${day.day}';
                      final count = dayCounts[key] ?? 0;
                      final isToday = day == today;
                      final isFuture = day.isAfter(today);
                      final isSel = key == _heatSelKey;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: isFuture
                            ? null
                            : () => setState(() {
                                  _heatSelKey = key;
                                  _heatSel = '${_md(day)}：$count 张';
                                }),
                        child: Padding(
                          padding: const EdgeInsets.all(1.5),
                          child: Container(
                            height: rowPitch - 3,
                            decoration: BoxDecoration(
                              color: isFuture
                                  ? Colors.transparent
                                  : cellColor(count),
                              borderRadius: BorderRadius.circular(4),
                              border: isSel
                                  ? Border.all(color: _kInk, width: 1.6)
                                  : isToday
                                      ? Border.all(
                                          color: _kBlueDark, width: 1.2)
                                      : null,
                            ),
                          ),
                        ),
                      );
                    }),
                ]),
              ),
          ],
        ),
        const SizedBox(height: 8),
        // 图例：少 → 多 + 分档阈值
        Row(children: [
          SizedBox(width: labelW),
          Text('少', style: TextStyle(fontSize: 10.5, color: _kGray)),
          const SizedBox(width: 4),
          for (final o in levelOpacity)
            Container(
              width: 12,
              height: 12,
              margin: const EdgeInsets.only(right: 3),
              decoration: BoxDecoration(
                color: _kBlue.withOpacity(o),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          Text('多', style: TextStyle(fontSize: 10.5, color: _kGray)),
          const Spacer(),
          Text('1 / 10 / 50 / 100 / 200+ 张',
              style: TextStyle(fontSize: 10.5, color: _kGray)),
        ]),
      ]),
    );
  }

  Widget _statCard(String label, String value, {String? sub}) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(AppRadius.xl),
          border: Border.all(color: AppColors.frostedBorder),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0A000000), blurRadius: 10, offset: Offset(0, 2))
          ],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: _kGray)),
          const SizedBox(height: 2),
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 20,
                  height: 1.3,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.6,
                  color: _kInk,
                  fontFeatures: [FontFeature.tabularFigures()])),
          if (sub != null) ...[
            const SizedBox(height: 2),
            Text(sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: _kGray)),
          ],
        ]),
      ),
    );
  }

  Widget _distSection(String title, Map<String, int> dist, int total) {
    final entries = dist.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    // 单项分布（如只有 V5 Full 100%）收为一行，不占一整区画满条。
    if (entries.length == 1) {
      final e = entries.first;
      return Row(children: [
        Expanded(
          child: Text('$title · $_rangeLabel',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
        ),
        Text('${e.key} · ${(e.value / total * 100).toStringAsFixed(0)}%'
            '（${e.value} 张）',
            style: TextStyle(fontSize: 13, color: _kGray)),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$title · $_rangeLabel',
          style: TextStyle(
              fontSize: 15, fontWeight: FontWeight.w600, color: _kInk)),
      const SizedBox(height: 10),
      for (final e in entries) ...[
        Row(children: [
          Expanded(
              child: Text(e.key,
                  style: TextStyle(fontSize: 13, color: _kInk))),
          Text('${e.value} · ${(e.value / total * 100).toStringAsFixed(0)}%',
              style: TextStyle(fontSize: 12, color: _kGray)),
        ]),
        const SizedBox(height: 4),
        LinearProgressIndicator(
          value: total == 0 ? 0 : e.value / total,
          minHeight: 8,
          backgroundColor: AppColors.fill2,
          color: _kBlue,
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
        const SizedBox(height: 10),
      ],
    ]);
  }
}
