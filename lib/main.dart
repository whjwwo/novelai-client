import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'accounts.dart';
import 'artist_tray.dart';
import 'background_gen.dart';
import 'booru.dart';
import 'ambient.dart';
import 'app_log.dart';
import 'api.dart';
import 'app_settings.dart';
import 'codex.dart';
import 'presets.dart';
import 'drag_select.dart';
import 'inpaint.dart';
import 'mascot.dart';
import 'official_presets.dart';
import 'metadata_guard.dart';
import 'upscale.dart';
import 'compare.dart';
import 'save_export.dart';
import 'dict.dart';
import 'amenorira.dart';
import 'completion_plus.dart';
import 'ecdict.dart';
import 'pinyin_data.dart';
import 'display_mode.dart';
import 'explore.dart';
import 'refs.dart';
import 'stats.dart';
import 'tags.dart';
import 'update_check.dart';

import 'theme.dart';

const Color kBlue = AppColors.blue;
const Color kBlueDark = AppColors.blueDeep;
const Color kInk = AppColors.ink;
const Color kGray = AppColors.ink2;
const Color kBg = AppColors.bg;
const Color kCard = AppColors.fillSolid;

/// 堆栈截断：保留前 14 行足够定位，又不把日志撑爆。
String _shortStack(StackTrace? stack) {
  if (stack == null) return '(无堆栈)';
  final lines = stack.toString().trim().split('\n');
  return lines.take(14).join('\n');
}

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    // 图片缓存扩容：灵感图库瀑布流+详情大图并存时默认 100MB 易被挤出，
    // 切浏览器回来关闭详情要整列重解码。扩到 256MB/600 张保留解码结果。
    PaintingBinding.instance.imageCache.maximumSizeBytes = 256 << 20;
    PaintingBinding.instance.imageCache.maximumSize = 600;
    await AppLog.instance.init();
    AppLog.instance.info('启动', '水苍玉 v0.8.51 启动');
    _startFrameMonitor();
    FlutterError.onError = (details) {
      AppLog.instance.error('异常',
          'FlutterError: ${details.exceptionAsString()}\n${_shortStack(details.stack)}');
      FlutterError.presentError(details);
    };
    // 平台/引擎层异步错误也留堆栈，避免只剩一行无从定位
    ui.PlatformDispatcher.instance.onError = (error, stack) {
      AppLog.instance
          .error('异常', '平台未捕获异常: $error\n${_shortStack(stack)}');
      return true;
    };
    runApp(const NovelAiApp());
  }, (error, stack) {
    AppLog.instance
        .error('异常', '未捕获异常: $error\n${_shortStack(stack)}');
  });
}

/// 帧监测：聚合 frame timings，每 10 秒若有掉帧写入日志，
/// 便于导出定位卡顿（>8ms 超 120Hz 预算，>16ms 超 60Hz 预算）。
void _startFrameMonitor() {
  var frames = 0, over8 = 0, over16 = 0, worstUs = 0, totalUs = 0;
  var windowStart = DateTime.now();
  SchedulerBinding.instance.addTimingsCallback((timings) {
    for (final t in timings) {
      final us = t.totalSpan.inMicroseconds;
      frames++;
      totalUs += us;
      if (us > worstUs) worstUs = us;
      if (us > 8000) over8++;
      if (us > 16000) over16++;
    }
    final now = DateTime.now();
    if (now.difference(windowStart).inSeconds >= 10 && frames > 0) {
      if (over16 > 0 || over8 > frames ~/ 4) {
        AppLog.instance.warn(
            '帧率',
            '10s 帧=$frames 平均=${(totalUs / frames / 1000).toStringAsFixed(1)}ms '
                '最差=${(worstUs / 1000).toStringAsFixed(1)}ms >8ms=$over8 >16ms=$over16');
      }
      frames = 0;
      over8 = 0;
      over16 = 0;
      worstUs = 0;
      totalUs = 0;
      windowStart = now;
    }
  });
}

class NovelAiApp extends StatelessWidget {
  const NovelAiApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '水苍玉',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: const _SplashGate(),
    );
  }
}

/// 启动页门：水苍玉启动页短暂展示（点按可跳过），主页在底层同步加载，
/// 结束后交叉淡入，不拖慢首屏可用时间。
class _SplashGate extends StatefulWidget {
  const _SplashGate();
  @override
  State<_SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<_SplashGate> {
  bool _splashDone = false;
  bool _fading = false;
  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      const HomePage(),
      if (!_splashDone)
        Positioned.fill(
          child: IgnorePointer(
            ignoring: _fading,
            child: AnimatedOpacity(
              opacity: _fading ? 0 : 1,
              duration: const Duration(milliseconds: 450),
              curve: AppMotion.ease,
              onEnd: () {
                if (_fading && mounted) setState(() => _splashDone = true);
              },
              child: MascotSplash(
                  onDone: () {
                    if (mounted) setState(() => _fading = true);
                  }),
            ),
          ),
        ),
    ]);
  }
}

class GenImage {
  String path;
  String prompt;
  String uc;
  String charPrompt;
  int seed;
  String model;
  int width;
  int height;
  bool favorite;
  int createdAt;
  String kind; // 文生图 / 图生图 / 超分 / 局部重绘
  int refCount; // 精确参考张数
  String sourcePath; // 超分/重绘的原图路径（删除不级联）
  String scaleLabel; // 超分倍数标记，如 x2
  bool stripped; // 超分副本已擦除元数据
  int steps; // 生成步数（详情参数行）
  double cfg; // 生成 CFG
  String title; // 作品名（导入元数据/生成时写入，可空）
  GenImage({
    required this.path,
    required this.prompt,
    required this.uc,
    required this.charPrompt,
    required this.seed,
    required this.model,
    required this.width,
    required this.height,
    this.favorite = false,
    required this.createdAt,
    this.kind = '文生图',
    this.refCount = 0,
    this.sourcePath = '',
    this.scaleLabel = '',
    this.stripped = false,
    this.steps = 23,
    this.cfg = 5,
    this.title = '',
  });
  Map<String, dynamic> toJson() => {
        'path': path,
        'prompt': prompt,
        'uc': uc,
        'charPrompt': charPrompt,
        'seed': seed,
        'model': model,
        'width': width,
        'height': height,
        'favorite': favorite,
        'createdAt': createdAt,
        'kind': kind,
        'refCount': refCount,
        'sourcePath': sourcePath,
        'scaleLabel': scaleLabel,
        'stripped': stripped,
        'steps': steps,
        'cfg': cfg,
        'title': title,
      };
  factory GenImage.fromJson(Map<String, dynamic> j) => GenImage(
        path: j['path'] as String,
        prompt: (j['prompt'] ?? '') as String,
        uc: (j['uc'] ?? '') as String,
        charPrompt: (j['charPrompt'] ?? '') as String,
        seed: (j['seed'] as num?)?.toInt() ?? 0,
        model: (j['model'] ?? '') as String,
        width: (j['width'] as num?)?.toInt() ?? 832,
        height: (j['height'] as num?)?.toInt() ?? 1216,
        favorite: j['favorite'] == true,
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        kind: (j['kind'] ?? '文生图') as String,
        refCount: (j['refCount'] as num?)?.toInt() ?? 0,
        sourcePath: (j['sourcePath'] ?? '') as String,
        scaleLabel: (j['scaleLabel'] ?? '') as String,
        stripped: j['stripped'] == true,
        steps: (j['steps'] as num?)?.toInt() ?? 23,
        cfg: (j['cfg'] as num?)?.toDouble() ?? 5,
        title: (j['title'] ?? '') as String,
      );
}

extension GenImageDisplay on GenImage {
  String get modelLabel => switch (model) {
        'nai-diffusion-5-full' => 'V5 Full',
        'nai-diffusion-5-curated' => 'V5 Curated',
        'nai-diffusion-4-5-full' => 'V4.5 Full',
        'nai-diffusion-4-5-curated' => 'V4.5 Curated',
        _ => model.isEmpty ? '外部图片' : model,
      };
  String get ratioLabel {
    final r = height == 0 ? 1.0 : width / height;
    if (r < 0.62) return '长';
    if (r < 0.9) return '竖';
    if (r <= 1.1) return '方';
    return '横';
  }

  String get displayTitle {
    if (title.isNotEmpty) return title;
    if (prompt.contains('cold jade') || prompt.contains('porcelain glaze')) {
      return '冷玉暖烛';
    }
    return switch (kind) {
      '超分' => '超分图片',
      '导入' => '导入图片',
      '图生图' => '图生图作品',
      '局部重绘' => '局部重绘作品',
      _ => '生成作品',
    };
  }
}

class ModelOption {
  final String id;
  final String label;
  const ModelOption(this.id, this.label);
  bool get isV5 => id.contains('diffusion-5');
}

const List<ModelOption> kModels = [
  ModelOption('nai-diffusion-5-full', 'V5 Full'),
  ModelOption('nai-diffusion-5-curated', 'V5 Curated'),
  ModelOption('nai-diffusion-4-5-full', 'V4.5 Full'),
  ModelOption('nai-diffusion-4-5-curated', 'V4.5 Curated'),
];

extension ModelOptionNote on ModelOption {
  String get note => switch (id) {
        'nai-diffusion-5-full' => 'V5 额度内 · 精确参考可用',
        'nai-diffusion-5-curated' => 'V5 额度内 · 精选模型',
        'nai-diffusion-4-5-full' => 'Opus 免费窗 · 不占 V5 额度',
        'nai-diffusion-4-5-curated' => 'Opus 免费窗 · 精选模型',
        _ => id,
      };
}

/// 模型选择悬浮小窗（设置同款毛玻璃面板）：锚定顶部模型胶囊下方弹出，
/// 点选即切换；长按上下拖动可预览切换（与全 App 拖动设计一致）。
class _ModelPickerPanel extends StatefulWidget {
  final ModelOption current;
  const _ModelPickerPanel({required this.current});
  @override
  State<_ModelPickerPanel> createState() => _ModelPickerPanelState();
}

class _ModelPickerPanelState extends State<_ModelPickerPanel> {
  static const double _rowH = 46;
  int? _preview;
  double _dragStartY = 0;
  int _dragStartIndex = 0;

  int get _currentIndex => kModels.indexWhere((m) => m.id == widget.current.id);

  void _onLongPressStart(LongPressStartDetails d) {
    _dragStartY = d.localPosition.dy;
    _dragStartIndex = _currentIndex < 0 ? 0 : _currentIndex;
    setState(() => _preview = _dragStartIndex);
    HapticFeedback.selectionClick();
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d) {
    final delta = ((d.localPosition.dy - _dragStartY) / _rowH).round();
    final idx = (_dragStartIndex + delta).clamp(0, kModels.length - 1);
    if (idx != _preview) {
      setState(() => _preview = idx);
      HapticFeedback.selectionClick();
    }
  }

  void _onLongPressEnd(LongPressEndDetails d) {
    final idx = _preview;
    setState(() => _preview = null);
    if (idx != null) Navigator.pop(context, kModels[idx]);
  }

  @override
  Widget build(BuildContext context) {
    return Frosted(
      blur: 6,
      color: const Color(0xF5FFFFFF),
      borderRadius: BorderRadius.circular(AppRadius.panel),
      border: Border.all(color: const Color(0x8CFFFFFF), width: 0.5),
      shadows: AppShadow.lg,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 6, 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(10, 0, 10, 6),
              child: Row(children: [
                Text('模型',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: AppColors.ink2)),
              ]),
            ),
            GestureDetector(
              onLongPressStart: _onLongPressStart,
              onLongPressMoveUpdate: _onLongPressMove,
              onLongPressEnd: _onLongPressEnd,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < kModels.length; i++) ...[
                  if (i > 0)
                    const Padding(
                      padding: EdgeInsets.only(left: 12),
                      child: Divider(
                          height: 0.5,
                          thickness: 0.5,
                          color: AppColors.separator),
                    ),
                  _row(i),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _row(int i) {
    final m = kModels[i];
    final selected = m.id == widget.current.id;
    final previewing = _preview == i;
    final highlighted = previewing || (_preview == null && selected);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.pop(context, m),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: AppMotion.ease,
        height: _rowH,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: highlighted
              ? AppColors.blue.withOpacity(previewing ? 0.14 : 0.08)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Row(children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(m.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color:
                            highlighted ? AppColors.blueDeep : AppColors.ink)),
                const SizedBox(height: 2),
                Text(m.note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        const TextStyle(fontSize: 11.5, color: AppColors.ink2)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          AnimatedScale(
            scale: selected ? 1 : 0.6,
            duration: const Duration(milliseconds: 220),
            curve: AppMotion.fluidSpring,
            child: AnimatedOpacity(
              opacity: selected ? 1 : 0,
              duration: const Duration(milliseconds: 160),
              child: Container(
                width: 21,
                height: 21,
                decoration: const BoxDecoration(
                    color: AppColors.blue, shape: BoxShape.circle),
                child: const Icon(Icons.check_rounded,
                    size: 14, color: Colors.white),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// 生成尺寸选项：主页分辨率快捷小窗与参数页共用同一份数据，切换即同步。
class SizeOption {
  final String label;
  final int width;
  final int height;
  const SizeOption(this.label, this.width, this.height);
  String get dims => '$width×$height';
  bool get inQuota => width * height <= 1100000;
  String get note => inQuota ? 'V5 额度内' : '大图 · 扣 Anlas';
}

const List<SizeOption> kSizeOptions = [
  SizeOption('竖', 832, 1216),
  SizeOption('横', 1216, 832),
  SizeOption('方', 1024, 1024),
  SizeOption('长', 832, 1536),
  SizeOption('大竖', 1024, 1536),
  SizeOption('大横', 1536, 1024),
];

/// 分辨率选择悬浮小窗：锚定模型胶囊下方的生图分辨率小胶囊弹出，
/// 点选即切换；长按上下拖动可预览切换（与模型小窗同一语言）。
class _SizePickerPanel extends StatefulWidget {
  final int width; // 生成设置分辨率
  final int height;
  final int? imageWidth; // 当前效果图实际分辨率（无图为 null）
  final int? imageHeight;
  const _SizePickerPanel(
      {required this.width,
      required this.height,
      this.imageWidth,
      this.imageHeight});
  @override
  State<_SizePickerPanel> createState() => _SizePickerPanelState();
}

class _SizePickerPanelState extends State<_SizePickerPanel> {
  static const double _rowH = 44;
  int? _preview;
  double _dragStartY = 0;
  int _dragStartIndex = 0;

  int get _currentIndex => kSizeOptions
      .indexWhere((s) => s.width == widget.width && s.height == widget.height);

  void _onLongPressStart(LongPressStartDetails d) {
    _dragStartY = d.localPosition.dy;
    _dragStartIndex = _currentIndex < 0 ? 0 : _currentIndex;
    setState(() => _preview = _dragStartIndex);
    HapticFeedback.selectionClick();
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d) {
    final delta = ((d.localPosition.dy - _dragStartY) / _rowH).round();
    final idx = (_dragStartIndex + delta).clamp(0, kSizeOptions.length - 1);
    if (idx != _preview) {
      setState(() => _preview = idx);
      HapticFeedback.selectionClick();
    }
  }

  void _onLongPressEnd(LongPressEndDetails d) {
    final idx = _preview;
    setState(() => _preview = null);
    if (idx != null) Navigator.pop(context, kSizeOptions[idx]);
  }

  @override
  Widget build(BuildContext context) {
    return Frosted(
      blur: 6,
      color: const Color(0xF5FFFFFF),
      borderRadius: BorderRadius.circular(AppRadius.panel),
      border: Border.all(color: const Color(0x8CFFFFFF), width: 0.5),
      shadows: AppShadow.lg,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 6, 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('生成分辨率',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: AppColors.ink2)),
                    const SizedBox(height: 2),
                    Text(
                      widget.imageWidth == null
                          ? '当前无图 · 生成设置 ${widget.width}×${widget.height}'
                          : (widget.imageWidth == widget.width &&
                                  widget.imageHeight == widget.height)
                              ? '当前图 ${widget.imageWidth}×${widget.imageHeight} · 与生成设置一致'
                              : '当前图 ${widget.imageWidth}×${widget.imageHeight} · 生成设置 ${widget.width}×${widget.height}',
                      style: const TextStyle(
                          fontSize: 10.5,
                          color: AppColors.ink3,
                          fontFeatures: [FontFeature.tabularFigures()]),
                    ),
                  ]),
            ),
            GestureDetector(
              onLongPressStart: _onLongPressStart,
              onLongPressMoveUpdate: _onLongPressMove,
              onLongPressEnd: _onLongPressEnd,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < kSizeOptions.length; i++) ...[
                  if (i > 0)
                    const Padding(
                      padding: EdgeInsets.only(left: 44),
                      child: Divider(
                          height: 0.5,
                          thickness: 0.5,
                          color: AppColors.separator),
                    ),
                  _row(i),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _row(int i) {
    final s = kSizeOptions[i];
    final selected = s.width == widget.width && s.height == widget.height;
    final previewing = _preview == i;
    final highlighted = previewing || (_preview == null && selected);
    // 比例小图示：按真实宽高比缩进 22×22 框
    final ratio = s.width / s.height;
    final gw = ratio >= 1 ? 22.0 : 22.0 * ratio;
    final gh = ratio >= 1 ? 22.0 / ratio : 22.0;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.pop(context, s),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: AppMotion.ease,
        height: _rowH,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: highlighted
              ? AppColors.blue.withOpacity(previewing ? 0.14 : 0.08)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Row(children: [
          SizedBox(
            width: 24,
            child: Center(
              child: Container(
                width: gw,
                height: gh,
                decoration: BoxDecoration(
                  color: highlighted
                      ? AppColors.blue.withOpacity(0.18)
                      : AppColors.fill,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(
                      color: highlighted
                          ? AppColors.blue.withOpacity(0.55)
                          : AppColors.ink3.withOpacity(0.5),
                      width: 1),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Row(children: [
              Text(s.label,
                  style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                      color: highlighted ? AppColors.blueDeep : AppColors.ink)),
              const SizedBox(width: 8),
              Text(s.dims,
                  style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.ink2,
                      fontFeatures: [FontFeature.tabularFigures()])),
            ]),
          ),
          if (widget.imageWidth == s.width &&
              widget.imageHeight == s.height) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.fill,
                borderRadius: BorderRadius.circular(99),
              ),
              child: const Text('当前图',
                  style: TextStyle(fontSize: 9.5, color: AppColors.ink2)),
            ),
            const SizedBox(width: 5),
          ],
          Text(s.note,
              style: TextStyle(
                  fontSize: 11,
                  color: s.inQuota ? AppColors.ink3 : AppColors.orange)),
          const SizedBox(width: 8),
          AnimatedScale(
            scale: selected ? 1 : 0.6,
            duration: const Duration(milliseconds: 220),
            curve: AppMotion.fluidSpring,
            child: AnimatedOpacity(
              opacity: selected ? 1 : 0,
              duration: const Duration(milliseconds: 160),
              child: Container(
                width: 21,
                height: 21,
                decoration: const BoxDecoration(
                    color: AppColors.blue, shape: BoxShape.circle),
                child: const Icon(Icons.check_rounded,
                    size: 14, color: Colors.white),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// 权重高亮编辑控制器：1.3::text:: 段落显示蓝色。
/// 画师名粘连检测：artist:xxx 后紧跟 :: 或 , 且名字含数字/下划线/连字符/括号
/// 等易粘连字符时，NAI 可能识别异常（出鬼图），名字后需补空格。
final RegExp _gluedArtistRe = RegExp(r'artist:([^\s:,]+?)(::|,)');

bool _isGluedArtistName(String name) => name.contains(RegExp(r'[0-9_\-()]'));

List<String> findGluedArtists(String text) {
  final out = <String>[];
  for (final m in _gluedArtistRe.allMatches(text)) {
    final name = m.group(1)!;
    if (_isGluedArtistName(name) && !out.contains(name)) out.add(name);
  }
  return out;
}

String fixGluedArtists(String text) {
  return text.replaceAllMapped(_gluedArtistRe, (m) {
    final name = m.group(1)!;
    if (!_isGluedArtistName(name)) return m.group(0)!;
    return 'artist:$name ${m.group(2)}';
  });
}

final RegExp _weightPattern =
    RegExp(r'(-?\d+(?:\.\d+)?::[^:]*?::)|(\{\{[^}]*?\}\})|(\[\[[^\]]*?\]\])');

class HighlightController extends TextEditingController {
  HighlightController({super.text});

  /// 画师替换位区间（-1 = 无），浅紫底标记（已设则常驻显示）
  int slotStart = -1;
  int slotEnd = -1;
  bool showSlot = false;

  /// 固定标签段区间，浅粉底标记
  List<({int start, int end})> fixedSegs = const [];
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final spans = <TextSpan>[];
    // 权重段高亮底色：正权重浅蓝、负权重浅橙红；{{}}/[[ ]] 浅紫
    final pattern = _weightPattern;
    var last = 0;
    for (final m in pattern.allMatches(text)) {
      if (m.start > last)
        spans.add(TextSpan(text: text.substring(last, m.start)));
      final seg = m.group(0)!;
      final isWeight = m.group(1) != null;
      final isNegative = isWeight && seg.startsWith('-');
      spans.add(TextSpan(
        text: seg,
        style: TextStyle(
          color: isNegative
              ? const Color(0xFFB5472A)
              : isWeight
                  ? kBlueDark
                  : const Color(0xFF6B4FA1),
          fontWeight: FontWeight.w600,
          backgroundColor: isNegative
              ? const Color(0x2EE8836B)
              : isWeight
                  ? const Color(0x2E0071E3)
                  : const Color(0x2E8B6FC7),
        ),
      ));
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    // 固定段（浅粉）/替换位（浅紫）标记：拆分已有 spans 叠底
    final marks = <({int start, int end, bool fixed})>[
      for (final f in fixedSegs)
        if (f.start >= 0 && f.end > f.start && f.end <= text.length)
          (start: f.start, end: f.end, fixed: true),
      if (showSlot &&
          slotStart >= 0 &&
          slotEnd > slotStart &&
          slotEnd <= text.length)
        (start: slotStart, end: slotEnd, fixed: false),
    ];
    if (marks.isNotEmpty) {
      final out = <TextSpan>[];
      var pos = 0;
      for (final sp in spans) {
        final t = sp.text ?? '';
        final segStart = pos;
        final segEnd = pos + t.length;
        pos = segEnd;
        final cuts = <int>{segStart, segEnd};
        for (final m in marks) {
          cuts.add(m.start.clamp(segStart, segEnd));
          cuts.add(m.end.clamp(segStart, segEnd));
        }
        final sorted = cuts.toList()..sort();
        for (var i = 0; i + 1 < sorted.length; i++) {
          final a = sorted[i], b = sorted[i + 1];
          if (a == b) continue;
          final fixed = marks.any((m) => m.fixed && a >= m.start && b <= m.end);
          final slot = marks.any((m) => !m.fixed && a >= m.start && b <= m.end);
          out.add(TextSpan(
            text: t.substring(a - segStart, b - segStart),
            style: (sp.style ?? const TextStyle()).copyWith(
              backgroundColor: slot
                  ? const Color(0x408B6FC7)
                  : fixed
                      ? const Color(0x38E86BA7)
                      : null,
              decoration: (slot || fixed) ? TextDecoration.underline : null,
              decorationColor:
                  slot ? const Color(0xFF8B6FC7) : const Color(0xFFE86BA7),
              decorationThickness: 2,
            ),
          ));
        }
      }
      return TextSpan(style: style, children: out);
    }
    return TextSpan(style: style, children: spans);
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _api = NovelAiApi();
  final _random = Random();

  Subscription? _sub;
  String? get _token => AccountManager.instance.active?.token;
  AppSettings get _settings => SettingsStore.instance.settings;
  bool _batchCancel = false;
  int _batchTotal = 1;
  int _batchIndex = 0;
  bool _loadingSub = false;
  String? _subError;
  DateTime? _subUpdatedAt;
  int _subSeq = 0;

  ModelOption _model = kModels.first;
  final GlobalKey _modelCapsuleKey = GlobalKey();
  final GlobalKey _resolutionKey = GlobalKey();
  final _prompt = HighlightController(
      text:
          '1girl, solo, long silver hair, red eyes, white dress, looking at viewer, upper body, candlelight, warm rim light, detailed face');
  final _uc = HighlightController(
      text:
          'lowres, bad anatomy, bad hands, missing fingers, extra digit, fewer digits, cropped, worst quality, low quality, jpeg artifacts, signature, watermark, username, blurry, artist name');
  final _charPrompt = HighlightController();

  int _steps = 23;
  double _cfg = 5;
  String _sampler = 'k_euler_ancestral';
  int _width = 832;
  int _height = 1216;
  String _quality = 'light';
  String _ucPreset = 'none';
  Timer? _paramSaveTimer;
  int _seed = 20261217;
  bool _seedLocked = false;
  // 画师替换位（长按框选固定，速测/托盘只替换这一段）
  int _slotStart = -1;
  int _slotEnd = -1;
  String _slotText = '';
  bool _fixedMode = false; // 固定标签开关
  bool _artistTestMode = false; // 画师测试开关
  List<({int start, int end, String text})> _fixedSegs = [];
  // 画廊/灵感图库保活：页面常驻主页 Stack，隐藏切换不销毁，
  // 滚动位置/筛选/已加载列表全保留，不再重载，也不用返回悬浮窗。
  bool _galleryVisible = false;
  bool _exploreVisible = false;
  Widget? _galleryPageCache;
  Widget? _explorePageCache;
  String? _lastTestedArtist;
  Map<String, int>? _testedCache;
  int _testedCacheKey = -1;

  /// 已生成/测过的画师次数：持久记录与生成历史扫描合并取较大值。
  /// key 为 normalized 名（去下划线/空格小写）。
  Map<String, int> _testedArtists() {
    final key = _images.length * 1000003 +
        (_images.isEmpty ? 0 : _images.last.createdAt) +
        TestedArtistStore.instance.records.value.length * 7919 +
        TestedArtistStore.instance.records.value.values
            .fold<int>(0, (a, e) => a + ((e['count'] as num?)?.toInt() ?? 0));
    if (_testedCache != null && _testedCacheKey == key) return _testedCache!;
    final out = <String, int>{};
    final re = RegExp(r'artist:([^,]+?)(?=::|,|$)');
    for (final img in _images) {
      if (img.kind == '超分') continue; // 超分副本不重复计数
      final seen = <String>{};
      for (final m in re.allMatches(img.prompt)) {
        final name = m.group(1)!.trim();
        if (name.isEmpty) continue;
        final k = TestedArtistStore.normalize(name);
        if (seen.add(k)) out[k] = (out[k] ?? 0) + 1;
      }
    }
    TestedArtistStore.instance.records.value.forEach((k, v) {
      final c = (v['count'] as num?)?.toInt() ?? 0;
      if (c > (out[k] ?? 0)) out[k] = c;
    });
    _testedCache = out;
    _testedCacheKey = key;
    return out;
  }

  int _testedCountOf(String artist) =>
      _testedArtists()[TestedArtistStore.normalize(artist)] ?? 0;

  List<String> _artistsInPrompt(String prompt) {
    final re = RegExp(r'artist:([^,]+?)(?=::|,|$)');
    return [
      for (final m in re.allMatches(prompt))
        if (m.group(1)!.trim().isNotEmpty) m.group(1)!.trim()
    ];
  }

  List<GenImage> _images = [];
  int _current = 0;
  bool _generating = false;
  // 流畅度根治：高频状态走 ValueNotifier 局部刷新，不再 setState 整页
  final ValueNotifier<int> _genStepN = ValueNotifier(0);
  int get _genStep => _genStepN.value;
  set _genStep(int v) => _genStepN.value = v;
  Timer? _genTimer;
  // 流式生成中间帧（真实预览，替代假模糊）
  final ValueNotifier<Uint8List?> _streamFrameN = ValueNotifier(null);
  bool _genDoneFlash = false;
  // 看板娘状态：完成举手 / 失败轻拍各停留数秒后回闲时（深夜自动打哈欠）
  bool _mascotDone = false;
  bool _mascotFail = false;
  Timer? _mascotTimer;

  /// 参数记忆：模型/尺寸/步数/CFG/采样器/官方正面+负面预设全部落盘
  /// （设置文件串行原子写），重启保留，不再跳回默认。
  /// 滑杆拖动高频触发，防抖 400ms 合并写；生成前强制落盘一次。
  void _persistParams({bool immediate = false}) {
    void write() {
      final st = _settings;
      st.genModel = _model.id;
      st.defaultWidth = _width;
      st.defaultHeight = _height;
      st.defaultSteps = _steps;
      st.genCfg = _cfg;
      st.genSampler = _sampler;
      st.genQuality = _quality;
      st.genUcPreset = _ucPreset;
      SettingsStore.instance.save();
    }

    _paramSaveTimer?.cancel();
    if (immediate) {
      write();
    } else {
      _paramSaveTimer = Timer(const Duration(milliseconds: 400), write);
    }
  }

  MascotMood get _mascotMood {
    if (_autoUpscaling) return MascotMood.upscale;
    if (_generating) return MascotMood.generating;
    if (_mascotDone) return MascotMood.done;
    if (_mascotFail) return MascotMood.fail;
    final h = DateTime.now().hour;
    if (h >= 23 || h < 5) return MascotMood.night;
    return MascotMood.idle;
  }

  void _mascotFlash({required bool done}) {
    _mascotTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _mascotDone = done;
      _mascotFail = !done;
    });
    _mascotTimer = Timer(const Duration(milliseconds: 3600), () {
      if (mounted) {
        setState(() {
          _mascotDone = false;
          _mascotFail = false;
        });
      }
    });
  }
  // 生图后自动超分进程（局部刷新：主图胶囊/悬浮窗/生成按钮同步）
  final ValueNotifier<({String stage, double percent})?> _autoUpN =
      ValueNotifier(null);
  bool _autoUpscaling = false;
  bool _autoUpCancel = false;
  // 界面感知图片：当前氛围色调 + 凝聚动画触发序号
  final ValueNotifier<Color> _ambientN = ValueNotifier(AmbientTone.neutral);
  Color get _ambient => _ambientN.value;
  set _ambient(Color v) => _ambientN.value = v;
  String? _ambientPath;
  int _coalesceKey = 0;
  bool _funcOpen = false;
  bool _immersive = false;
  // 沉浸模式双指缩放：放大后平移不翻页，未放大时左右滑照常翻历史
  final TransformationController _zoomCtl = TransformationController();
  final ValueNotifier<bool> _zoomedN = ValueNotifier(false);
  Offset _doubleTapPos = Offset.zero;
  Size _zoomViewport = Size.zero;

  void _resetZoom() {
    _zoomCtl.value = Matrix4.identity();
    _zoomedN.value = false;
  }

  void _enterImmersive() {
    _resetZoom();
    AppLog.instance.info('沉浸', '进入沉浸模式');
    setState(() => _immersive = true);
  }

  /// 保底退出：点按空白/关闭钮/系统返回键都走这里，放大态同样生效。
  void _exitImmersive(String source) {
    if (!_immersive) return;
    AppLog.instance.info('沉浸', '退出沉浸模式（$source）');
    _resetZoom();
    if (mounted) setState(() => _immersive = false);
  }

  /// 变换矩阵钳制：缩放限 1–4、平移不超出视口+80 边距；
  /// 出现 NaN/无穷等异常值直接复位并记日志，杜绝图被推出屏外找不回。
  void _clampZoom() {
    final m = _zoomCtl.value;
    final scale = m.getMaxScaleOnAxis();
    final t = m.getTranslation();
    if (!scale.isFinite || !t.x.isFinite || !t.y.isFinite || scale <= 0) {
      AppLog.instance.warn('沉浸', '缩放矩阵异常 scale=$scale t=(${t.x},${t.y})，已复位');
      _resetZoom();
      return;
    }
    final cs = scale.clamp(1.0, 4.0);
    final w = _zoomViewport.width, h = _zoomViewport.height;
    var tx = t.x, ty = t.y;
    if (w > 0 && h > 0) {
      tx = tx.clamp(w * (1 - cs) - 80, 80.0);
      ty = ty.clamp(h * (1 - cs) - 80, 80.0);
    }
    if (cs != scale || tx != t.x || ty != t.y) {
      _zoomCtl.value = Matrix4.identity()
        ..translate(tx, ty)
        ..scale(cs);
    }
    _zoomedN.value = cs > 1.02;
  }

  Img2ImgConfig? _img2img;
  final List<PreciseRef> _preciseRefs = [];
  List<GenRecord> _records = [];
  // 圆点 scrub 状态
  bool _scrubbing = false;
  double _scrubStartX = 0;
  int _scrubStartIndex = 0;
  final ValueNotifier<double> _scrubPosN = ValueNotifier(0);
  double get _scrubPos => _scrubPosN.value;
  set _scrubPos(double v) => _scrubPosN.value = v; // 连续位置（含橡皮筋）

  Directory? _docsDir;

  GenImage? get _currentImage =>
      _images.isEmpty ? null : _images[_current.clamp(0, _images.length - 1)];

  // App 是否在前台（后台生成完成通知只在不在前台时发）
  bool _appForeground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appForeground = state == AppLifecycleState.resumed;
    if (_generating || _autoUpscaling) {
      AppLog.instance.info(
          '后台生成', '生命周期=$state 前台=$_appForeground 生成中=$_generating 自动超分=$_autoUpscaling');
    }
    // 回前台状态同步：生成结果已实时写入 _images，刷新界面即可
    if (_appForeground && mounted) setState(() {});
  }

  /// 首次生成时主动申请通知权限（后台生成开启且从未申请过时）。
  Future<void> _ensureNotifyPermission() async {
    if (!_settings.backgroundGenerate || _settings.notifyPermAsked) return;
    _settings.notifyPermAsked = true;
    await SettingsStore.instance.save();
    await BackgroundGen.requestNotificationPermission();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _paramSaveTimer?.cancel();
    _persistParams(immediate: true);
    _genTimer?.cancel();
    _mascotTimer?.cancel();
    _prompt.dispose();
    _uc.dispose();
    _charPrompt.dispose();
    _zoomCtl.dispose();
    _zoomedN.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _docsDir = await getApplicationDocumentsDirectory();
    () async {
      await PinyinDataManager.instance.init();
      await DictManager.instance.init();
      await AmenoriraManager.instance.init();
      CompletionHistory.instance.init();
      await EcdictManager.instance.init();
      // 拼音索引后台构建/复核，不阻塞界面
      DictManager.instance.ensurePinyinIndex();
      AmenoriraManager.instance.ensurePinyinIndex();
    }();
    await ArtistTrayStore.instance.init();
    await TestedArtistStore.instance.init();
    await AccountManager.instance.init();
    await SettingsStore.instance.init();
    applyHighRefreshRate(_settings.highRefreshRate);
    await CodexManager.instance.init();
    _width = _settings.defaultWidth;
    _height = _settings.defaultHeight;
    _steps = _settings.defaultSteps;
    _cfg = _settings.genCfg;
    _sampler = _settings.genSampler;
    _quality = _settings.genQuality;
    _ucPreset = _settings.genUcPreset;
    _model = kModels.firstWhere((m) => m.id == _settings.genModel,
        orElse: () => kModels.first);
    AppLog.instance.info('参数',
        '已恢复记忆参数 模型=${_model.label} ${_width}x$_height 步数=$_steps CFG=$_cfg 采样器=$_sampler 正面预设=$_quality 负面预设=$_ucPreset');
    final indexFile = File('${_docsDir!.path}/index.json');
    if (await indexFile.exists()) {
      try {
        final data =
            jsonDecode(await indexFile.readAsString()) as Map<String, dynamic>;
        final list = (data['images'] as List?) ?? const [];
        _images = list
            .map((e) => GenImage.fromJson(e as Map<String, dynamic>))
            .where((e) => File(e.path).existsSync())
            .toList();
        _current = _images.isEmpty ? 0 : _images.length - 1;
        if (data['prompt'] is String) _prompt.text = data['prompt'] as String;
        if (data['uc'] is String) _uc.text = data['uc'] as String;
        if (data['seed'] is num) _seed = (data['seed'] as num).toInt();
        final slot = data['artistSlot'];
        if (slot is Map) {
          _slotStart = (slot['start'] as num?)?.toInt() ?? -1;
          _slotEnd = (slot['end'] as num?)?.toInt() ?? -1;
          _slotText = (slot['text'] ?? '') as String;
          _syncSlotHighlight();
        }
        _seedLocked = data['seedLocked'] == true;
        _fixedMode = data['fixedMode'] == true;
        _artistTestMode = data['artistTestMode'] == true;
        _fixedSegs = ((data['fixedSegs'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => (
                  start: (e['start'] as num?)?.toInt() ?? -1,
                  end: (e['end'] as num?)?.toInt() ?? -1,
                  text: (e['text'] ?? '') as String,
                ))
            .where((e) => e.text.isNotEmpty)
            .toList();
        _syncFixedHighlight();
        _syncSlotHighlight();
        _records = ((data['records'] as List?) ?? const [])
            .map((e) => GenRecord.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {}
    }
    if (mounted) setState(() {});
    _updateAmbient();
    AppLog.instance.info('账户',
        '已加载 ${AccountManager.instance.accounts.length} 个账号，当前「${AccountManager.instance.active?.name ?? '无'}」');
    _refreshAllSubs();
    _maybePromptStartupPermissions();
    _maybeCheckUpdate();
  }

  /// 首次安装启动：中文说明用途后一次请求齐全运行时权限。
  /// 点「稍后」或拒绝都记已提示，不再反复弹；设置里可补开。
  Future<void> _maybePromptStartupPermissions() async {
    if (_settings.startupPermPrompted || !mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (!mounted || _settings.startupPermPrompted) return;
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('需要用到这些权限'),
        content: const Text(
            '通知：后台生成进度与完成提醒，切后台或锁屏也能知道结果。\n\n'
            '相册：图生图、精确参考时选图，以及把作品保存到相册。\n\n'
            '点「去授权」会一次请求齐全；现在不给也没关系，之后可在设置里补开，不会反复弹窗。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('稍后')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kBlue),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('去授权')),
        ],
      ),
    );
    _settings.startupPermPrompted = true;
    _settings.notifyPermAsked = true;
    await SettingsStore.instance.save();
    if (go == true) {
      final r = await BackgroundGen.requestStartupPermissions();
      if (mounted && (r['notifications'] != true || r['media'] != true)) {
        _toast('有权限未授予，可在设置「后台生成」里补开');
      }
    }
  }

  bool _updateDialogShowing = false;

  /// 启动自动检查更新：有新版必弹（除非关自动检查或已忽略该版本）。
  /// 失败/附件未上传/正在画廊灵感图库时延迟重试，不再一次错过整会话；
  /// 点「稍后」不记抑制，下次启动还会提示，只有「忽略此版本」才记。
  Future<void> _maybeCheckUpdate({int attempt = 0}) async {
    if (!_settings.autoCheckUpdate || _updateDialogShowing) return;
    await Future<void>.delayed(
        Duration(milliseconds: attempt == 0 ? 1600 : 20000));
    if (!mounted || !_settings.autoCheckUpdate) return;
    if (_galleryVisible || _exploreVisible) {
      if (attempt < 30) _maybeCheckUpdate(attempt: attempt + 1);
      return;
    }
    final result = await UpdateChecker.checkDetailed(preview: _settings.previewUpdate);
    if (!mounted) return;
    switch (result.status) {
      case UpdateCheckStatus.updateAvailable:
        final info = result.info!;
        if (info.version == _settings.lastUpdatePromptVersion) return;
        _showUpdateDialog(info);
      case UpdateCheckStatus.upToDate:
        return;
      case UpdateCheckStatus.noApkYet:
      case UpdateCheckStatus.failed:
        if (attempt < 30) _maybeCheckUpdate(attempt: attempt + 1);
    }
  }

  /// 设置里手动检查：任何结果都有明确反馈。
  Future<void> _manualCheckUpdate() async {
    _toast('正在检查更新…');
    final result = await UpdateChecker.checkDetailed(preview: _settings.previewUpdate);
    if (!mounted) return;
    switch (result.status) {
      case UpdateCheckStatus.updateAvailable:
        _showUpdateDialog(result.info!);
      case UpdateCheckStatus.upToDate:
        _toast('已是最新版 v$kAppVersion');
      case UpdateCheckStatus.noApkYet:
        _toast('发现新版本 ${result.remoteTag}，安装包还在上传，稍后再试');
      case UpdateCheckStatus.failed:
        _toast('检查更新失败，请确认网络后重试');
    }
  }

  void _showUpdateDialog(ReleaseInfo info) {
    if (_updateDialogShowing) return;
    _updateDialogShowing = true;
    final sizeMb = info.apkSize > 0
        ? ' · ${(info.apkSize / 1048576).toStringAsFixed(1)} MB'
        : '';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('发现新版本 ${info.tag}${info.prerelease ? '（预览版）' : ''}'),
        content: SingleChildScrollView(
          child: Text(
              '当前 v$kAppVersion$sizeMb\n\n${info.notes.isEmpty ? '更新内容见 GitHub Release。' : info.notes}'),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              _settings.lastUpdatePromptVersion = info.version;
              await SettingsStore.instance.save();
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('忽略此版本'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('稍后'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBlue),
            onPressed: () {
              Navigator.pop(context);
              _downloadAndInstall(info);
            },
            child: const Text('下载更新'),
          ),
        ],
      ),
    ).whenComplete(() => _updateDialogShowing = false);
  }

  Future<void> _downloadAndInstall(ReleaseInfo info) async {
    final progress = ValueNotifier<double>(0);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('正在下载 ${info.tag}'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(
                value: v > 0 ? v : null, color: kBlue),
            const SizedBox(height: 12),
            Text(v > 0 ? '${(v * 100).toStringAsFixed(0)}%' : '连接中…'),
          ]),
        ),
      ),
    );
    try {
      final apk = await UpdateChecker.download(info,
          onProgress: (v) => progress.value = v);
      if (!mounted) return;
      Navigator.pop(context); // 关进度框
      final r = await UpdateChecker.install(apk);
      if (!mounted) return;
      if (r == 'need_permission') {
        _toast('已打开安装权限设置，允许后回来在设置里点「检查更新」即可安装');
      } else if (r == 'error') {
        _toast('调起安装失败，可到 GitHub Release 手动下载');
      }
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      _toast('下载失败：$e');
    } finally {
      progress.dispose();
    }
  }

  bool _savingIndex = false;
  bool _indexDirty = false;

  Future<void> _saveIndex() async {
    if (_docsDir == null) return;
    if (_savingIndex) {
      _indexDirty = true; // 合并高频调用，写完再补一次最新状态
      return;
    }
    _savingIndex = true;
    try {
      do {
        _indexDirty = false;
        await _writeIndex();
      } while (_indexDirty);
    } finally {
      _savingIndex = false;
    }
  }

  Future<void> _writeIndex() async {
    if (_docsDir == null) return;
    final data = {
      'images': _images.map((e) => e.toJson()).toList(),
      'prompt': _prompt.text,
      'uc': _uc.text,
      'seed': _seed,
      'seedLocked': _seedLocked,
      'artistSlot': {'start': _slotStart, 'end': _slotEnd, 'text': _slotText},
      'fixedMode': _fixedMode,
      'artistTestMode': _artistTestMode,
      'fixedSegs': _fixedSegs
          .map((e) => {'start': e.start, 'end': e.end, 'text': e.text})
          .toList(),
      'records': _records.map((e) => e.toJson()).toList(),
    };
    final encoded = await compute(jsonEncode, data);
    await File('${_docsDir!.path}/index.json').writeAsString(encoded);
  }

  /// 查询当前账号订阅。序号防竞态：切换账号后旧请求结果直接丢弃。
  Future<void> _refreshSub() async {
    final account = AccountManager.instance.active;
    if (account == null || account.token.isEmpty) {
      if (mounted) {
        setState(() {
          _sub = null;
          _subError = null;
          _loadingSub = false;
        });
      }
      return;
    }
    final seq = ++_subSeq;
    final prev = AccountStatusStore.instance.of(account.id);
    AccountStatusStore.instance.set(
        account.id,
        AccountStatus(
            sub: prev?.sub, updatedAt: prev?.updatedAt, loading: true));
    if (mounted) setState(() => _loadingSub = true);
    try {
      final sub = await _api.subscription(account.token);
      AccountStatusStore.instance
          .set(account.id, AccountStatus(sub: sub, updatedAt: DateTime.now()));
      if (!mounted || seq != _subSeq) return;
      if (AccountManager.instance.activeId != account.id) return;
      setState(() {
        _sub = sub;
        _subError = null;
        _subUpdatedAt = DateTime.now();
      });
    } catch (e) {
      final msg = friendlyError(e);
      AccountStatusStore.instance.set(
          account.id,
          AccountStatus(
              sub: prev?.sub, error: msg, updatedAt: prev?.updatedAt));
      if (!mounted || seq != _subSeq) return;
      if (AccountManager.instance.activeId != account.id) return;
      setState(() => _subError = msg);
      _toast('账户状态查询失败：$msg');
    } finally {
      if (mounted && seq == _subSeq) {
        setState(() => _loadingSub = false);
      }
    }
  }

  /// 顺序查询全部账号状态（绝不并发），当前账号优先。
  Future<void> _refreshAllSubs() async {
    final accounts = AccountManager.instance.accounts;
    if (accounts.isEmpty) return;
    await _refreshSub();
    for (final account in accounts) {
      if (account.id == AccountManager.instance.activeId) continue;
      final prev = AccountStatusStore.instance.of(account.id);
      AccountStatusStore.instance.set(
          account.id,
          AccountStatus(
              sub: prev?.sub, updatedAt: prev?.updatedAt, loading: true));
      try {
        final sub = await _api.subscription(account.token);
        AccountStatusStore.instance.set(
            account.id, AccountStatus(sub: sub, updatedAt: DateTime.now()));
      } catch (e) {
        AccountStatusStore.instance.set(
            account.id,
            AccountStatus(
                sub: prev?.sub,
                error: friendlyError(e),
                updatedAt: prev?.updatedAt));
      }
    }
  }

  void _toastUndo(String msg, VoidCallback onUndo) {
    if (!mounted) return;
    showTopToast(context, msg, actionLabel: '撤销', onAction: onUndo);
  }

  void _toast(String msg, {String? badge}) {
    if (!mounted) return;
    showTopToast(context, msg, badge: badge);
  }

  bool get _inQuota =>
      _model.isV5 &&
      _sub != null &&
      (_sub!.usagePercent > 0 || _sub!.purchasedPercent > 0) &&
      _steps <= 28 &&
      _width * _height <= 1100000 &&
      _img2img == null;

  int get _activeRefCount => _preciseRefs.where((r) => r.enabled).length;

  /// 费用估算（Anlas）：图生图按强度折算，精确参考每张 5。
  int get _costAnlas {
    var cost = 0;
    if (!_inQuota) {
      cost +=
          _img2img != null ? (18 * _img2img!.strength).ceil().clamp(1, 99) : 18;
    }
    cost += _activeRefCount * 5;
    return cost;
  }

  String get _costText {
    if (_inQuota && _activeRefCount == 0) return '额度内生成 · 约 −0.06%';
    if (_inQuota) {
      return '额度内 · 精确参考 −${_activeRefCount * 5} Anlas';
    }
    return '约 −$_costAnlas Anlas';
  }

  /// 按当前生图设置预估：每张消耗的 V5 额度 %（832×1216·23步 ≈0.06%，
  /// 随像素数与步数缩放）。
  double get _quotaPerImage =>
      0.06 * (_width * _height / 1011712) * (_steps / 23);

  bool get _quotaEligible =>
      _model.isV5 &&
      _steps <= 28 &&
      _width * _height <= 1100000 &&
      _img2img == null;

  /// (额度内张数, Anlas 张数)：额度先行，精确参考 5 Anlas/张，
  /// 额度耗尽后约 18 Anlas/张（图生图按强度折算）。
  (int, int) _estimateImages(Subscription sub) {
    final refCost = _activeRefCount * 5;
    final baseCost =
        _img2img != null ? (18 * _img2img!.strength).ceil().clamp(1, 99) : 18;
    var quotaImages = 0;
    var anlasLeft = sub.anlas;
    if (_quotaEligible && _quotaPerImage > 0) {
      quotaImages =
          ((sub.usagePercent + sub.purchasedPercent) / _quotaPerImage).floor();
      if (refCost > 0) {
        final byAnlas = anlasLeft ~/ refCost;
        if (byAnlas < quotaImages) quotaImages = byAnlas;
      }
      anlasLeft -= quotaImages * refCost;
    }
    final anlasImages = anlasLeft ~/ (baseCost + refCost);
    return (quotaImages, anlasImages);
  }

  /// 常规额度回满预计时刻（额外额度不自动恢复）。
  String _quotaFullText(Subscription sub) {
    if (sub.usagePercent >= 100) return '常规额度已回满';
    if (sub.timeUntilNextPercent <= 0) return '回满时间暂不可用';
    final remain = 100 - sub.usagePercent;
    final secs = (remain * sub.timeUntilNextPercent).round();
    final base = _subUpdatedAt ?? DateTime.now();
    final full = base.add(Duration(seconds: secs));
    final now = DateTime.now();
    final hm =
        '${full.hour.toString().padLeft(2, '0')}:${full.minute.toString().padLeft(2, '0')}';
    final dayDiff = DateTime(full.year, full.month, full.day)
        .difference(DateTime(now.year, now.month, now.day))
        .inDays;
    final when = dayDiff <= 0
        ? '今天 $hm'
        : dayDiff == 1
            ? '明天 $hm'
            : '${full.month}月${full.day}日 $hm';
    final days = secs / 86400;
    final span = days >= 1
        ? '约 ${days.toStringAsFixed(1)} 天后'
        : '约 ${(secs / 3600).toStringAsFixed(1)} 小时后';
    return '预计 $when 回满（$span）';
  }

  void _cancelGenerate() {
    if (_autoUpscaling) {
      // 自动超分阶段取消：停引擎并停整批，原图保留（提示由超分流程发）
      _batchCancel = true;
      _autoUpCancel = true;
      RealsrEngine.cancel();
      return;
    }
    _batchCancel = true;
    _streamFrameN.value = null;
    BackgroundGen.stop();
    _api.cancel();
    _genTimer?.cancel();
    if (mounted) {
      setState(() {
        _generating = false;
        _genStep = 0;
      });
    }
    _toast(_batchTotal > 1 ? '已取消整批生成' : '已取消生成');
    _refreshSub();
  }

  /// 生成：batch>1 时严格顺序单图请求、每张间隔至少 2 秒，绝不并发
  /// （Xie 明确怕封号风险）。失败自动停并报告已完成数。
  Future<void> _generate({int batch = 1, BuildContext? sheetContext}) async {
    if (_generating) return;
    if (_token == null || _token!.isEmpty) {
      _toast('先在设置里录入 NovelAI Token');
      _openSettings();
      return;
    }
    final token = _token!;
    // 生成前画师名粘连检测
    final glued = <String>{
      ...findGluedArtists(_prompt.text),
      ...findGluedArtists(_uc.text),
      ...findGluedArtists(_charPrompt.text),
    };
    if (glued.isNotEmpty) {
      final ctx = sheetContext ?? context;
      final choice = await showDialog<String>(
        context: ctx,
        builder: (context) => AlertDialog(
          title: const Text('画师名可能粘连'),
          content: Text(
              '${glued.map((n) => 'artist:$n').join('、')} 名字后紧跟分隔符，NAI 可能识别异常出鬼图。建议名字后补空格再生成。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, 'cancel'),
                child: const Text('取消')),
            TextButton(
                onPressed: () => Navigator.pop(context, 'raw'),
                child: const Text('直接生成')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kBlue),
              onPressed: () => Navigator.pop(context, 'fix'),
              child: const Text('修复并生成'),
            ),
          ],
        ),
      );
      if (choice == null || choice == 'cancel') return;
      if (choice == 'fix') {
        for (final c in [_prompt, _uc, _charPrompt]) {
          c.text = fixGluedArtists(c.text);
        }
        _saveIndex();
        if (mounted) setState(() {});
      }
    }
    _persistParams(immediate: true);
    _batchCancel = false;
    _batchTotal = batch;
    var completed = 0;
    var autoUpDone = 0;
    String? lastImagePath;
    String? genFailure;
    // 后台生成：首次生成主动申请通知权限，随后前台服务保活全程
    await _ensureNotifyPermission();
    if (_settings.backgroundGenerate) {
      await BackgroundGen.start(
          batch > 1 ? '批量生成中（共 $batch 张）' : '正在生成',
          '生成进行中，可切到后台或锁屏等待');
    }
    for (var i = 1; i <= batch; i++) {
      if (_batchCancel) break;
      if (i > 1) {
        // 顺序间隔：上一张完成后再等至少 2 秒才发下一张
        await Future<void>.delayed(const Duration(seconds: 2));
        if (_batchCancel) break;
      }
      final seed = _seedLocked ? _seed : _random.nextInt(4294967295);
      setState(() {
        _generating = true;
        _streamFrameN.value = null;
        _genStep = 0;
        _batchIndex = i;
        _seed = seed;
      });
      _genTimer?.cancel();
      _genTimer = Timer.periodic(const Duration(milliseconds: 500), (t) {
        if (!mounted || !_generating) {
          t.cancel();
          return;
        }
        if (_genStep < _steps - 1) _genStep++; // 局部通知，不重建整页
        BackgroundGen.update(
            batch > 1 ? '批量生成中 $i/$batch' : '正在生成',
            '第 $_genStep/$_steps 步',
            progress: _steps == 0 ? -1 : (_genStep * 100 ~/ _steps));
      });
      try {
        final bytes = await _api.generate(
          token: token,
          model: _model.id,
          prompt: _prompt.text,
          negativePrompt: _uc.text,
          characterPrompt: _charPrompt.text,
          width: _width,
          height: _height,
          steps: _steps,
          scale: _cfg,
          sampler: _sampler,
          seed: seed,
          qualityTags: _quality,
          ucPreset: _ucPreset,
          img2img: _img2img,
          preciseRefs: _preciseRefs,
          streamPreview: _settings.streamPreview,
          onStreamFrame: (frame, stepIx) {
            _genTimer?.cancel(); // 有真实帧后步数以帧为准
            _streamFrameN.value = frame;
            if (stepIx != null) {
              _genStep = (stepIx + 1).clamp(0, _steps);
            } else if (_genStep < _steps - 1) {
              _genStep++;
            }
            BackgroundGen.update(
                batch > 1 ? '批量生成中 $i/$batch' : '正在生成',
                '第 $_genStep/$_steps 步',
                progress: _steps == 0 ? -1 : (_genStep * 100 ~/ _steps));
          },
        );
        _genTimer?.cancel();
        if (_batchCancel) break;
        final dir = Directory('${_docsDir!.path}/images');
        await dir.create(recursive: true);
        final file =
            File('${dir.path}/${DateTime.now().millisecondsSinceEpoch}_$i.png');
        if (bytes.length < 1024) {
          throw Exception('生成返回图片数据异常（${bytes.length} 字节），未保存');
        }
        await file.writeAsBytes(bytes, flush: true);
        AppLog.instance.info('生成', '图片已保存 ${file.path} ${bytes.length} 字节');
        final img = GenImage(
          path: file.path,
          prompt: _prompt.text,
          uc: _uc.text,
          charPrompt: _charPrompt.text,
          seed: seed,
          model: _model.id,
          width: _width,
          height: _height,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          kind: _img2img != null ? '图生图' : '文生图',
          refCount: _activeRefCount,
          steps: _steps,
          cfg: _cfg,
        );
        _records.add(GenRecord(
          createdAt: img.createdAt,
          model: _model.id,
          costAnlas: _costAnlas,
          inQuota: _inQuota,
          feature: _img2img != null
              ? '图生图'
              : _activeRefCount > 0
                  ? '精确参考'
                  : '文生图',
        ));
        // 记录已测画师（删图后仍保留，避免重复测试浪费额度）
        for (final a in _artistsInPrompt(_prompt.text)) {
          TestedArtistStore.instance.record(a);
        }
        completed++;
        lastImagePath = img.path;
        setState(() {
          _images.add(img);
          _current = _images.length - 1;
          _genStep = _steps;
          _streamFrameN.value = null;
          _coalesceKey++;
        });
        _ambientPath = null;
        _updateAmbient();
        await _saveIndex();
        // 生图后自动超分（顺序执行，批量时逐张完成后超分再下一张）
        if (await _maybeAutoUpscale(img)) {
          autoUpDone++;
          lastImagePath = _currentImage?.path ?? lastImagePath;
        }
      } catch (e) {
        _genTimer?.cancel();
        genFailure = '$e';
        if (!_batchCancel) _mascotFlash(done: false);
        if (!_batchCancel && mounted) {
          _toast(
              batch > 1 ? '第 $i 张失败，已完成 $completed/$batch 张，已自动停止：$e' : '$e');
        }
        break;
      }
    }
    _genTimer?.cancel();
    if (mounted) {
      setState(() {
        _generating = false;
        _genStep = 0;
        _batchIndex = 0;
        _genDoneFlash = completed > 0 && !_batchCancel;
      });
      if (completed > 0 && !_batchCancel) {
        _mascotFlash(done: true);
        _toast(
            batch > 1
                ? '批量生成完成 $completed/$batch 张${autoUpDone > 0 ? ' · 已自动超分 $autoUpDone 张' : ''}'
                : autoUpDone > 0
                    ? '生成完成 · 已自动超分'
                    : '生成完成',
            badge: _inQuota && _activeRefCount == 0
                ? 'V5额度 −0.06%'
                : '−$_costAnlas Anlas');
        Timer(const Duration(milliseconds: 900), () {
          if (mounted) setState(() => _genDoneFlash = false);
        });
        if (_settings.autoCollapseSheet &&
            sheetContext != null &&
            sheetContext.mounted) {
          Navigator.pop(sheetContext);
        }
      }
    }
    _batchTotal = 1;
    await BackgroundGen.stop();
    // 后台完成通知：仅 App 不在前台时发，前台沿用应用内 Toast 不重复打扰
    if (_settings.notifyOnComplete && !_appForeground && !_batchCancel) {
      if (completed > 0) {
        await BackgroundGen.notifyResult(
          batch > 1 ? '批量生成完成 $completed/$batch 张' : '生成完成',
          autoUpDone > 0
              ? '已自动超分 $autoUpDone 张，点按回到应用看图'
              : '点按回到应用看图',
          imagePath: lastImagePath,
        );
      } else if (genFailure != null) {
        await BackgroundGen.notifyResult('生成失败', genFailure);
      }
    }
    _refreshSub();
  }

  /// 生图后自动超分：沿用超分面板模型/倍率/深度设置；
  /// 擦除开关开启时同时擦除元数据。失败/取消不影响原图。
  /// 返回是否成功入画廊超分区。
  Future<bool> _maybeAutoUpscale(GenImage img) async {
    final st = _settings;
    if (!st.autoUpscale && !st.autoUpscaleStrip) return false;
    final strip = st.autoUpscaleStrip;
    final model = kUpscaleModels.firstWhere((m) => m.dirName == st.upscaleModel,
        orElse: () => kUpscaleModels.first);
    final scale = model.scales.contains(st.upscaleScale)
        ? st.upscaleScale
        : model.scales.first;
    if (!await RealsrEngine.isSupported()) {
      AppLog.instance.warn('自动超分', '设备不支持本地超分，跳过（原图保留）');
      _toast('自动超分跳过：设备不支持，原图保留');
      return false;
    }
    final outDir = Directory('${_docsDir!.path}/images');
    await outDir.create(recursive: true);
    final outputPath =
        '${outDir.path}/sr_auto_${DateTime.now().millisecondsSinceEpoch}.png';
    _autoUpscaling = true;
    _autoUpCancel = false;
    _autoUpN.value = (stage: '准备', percent: -1);
    AppLog.instance.info('自动超分',
        '开始 ${model.label} x$scale 擦除=$strip 深度=${st.upscaleDeep} 输入=${img.path}');
    final sub = RealsrEngine.progressStream().listen((e) {
      final raw = (e['percent'] as num?)?.toDouble() ?? -1;
      _autoUpN.value = (
        stage: e['stage'] as String? ?? _autoUpN.value?.stage ?? '推理',
        percent: raw < 0 ? -1 : (raw > 1 ? raw / 100 : raw).clamp(0.0, 1.0),
      );
      final cur = _autoUpN.value;
      if (cur == null) return;
      final pct = cur.percent;
      BackgroundGen.update('自动超分中',
          '${cur.stage}${pct >= 0 ? ' ${(pct * 100).round()}%' : ''}',
          progress: pct >= 0 ? (pct * 100).round() : -1);
    }, onError: (_) {});
    try {
      final result = await RealsrEngine.upscale(
        inputPath: img.path,
        outputPath: outputPath,
        modelDirName: model.dirName,
        scale: scale,
        stripMetadata: strip,
        deepAntiWatermark: strip && st.upscaleDeep,
        customMetaEnabled: st.customMetaEnabled,
        customMetaPositive: st.customMetaPositive,
        customMetaNegative: st.customMetaNegative,
      );
      await sub.cancel();
      if (_autoUpCancel) throw Exception('cancelled');
      final up = GenImage(
        path: result.outputPath,
        prompt: img.prompt,
        uc: img.uc,
        charPrompt: img.charPrompt,
        seed: img.seed,
        model: img.model,
        width: result.width > 0 ? result.width : img.width * scale,
        height: result.height > 0 ? result.height : img.height * scale,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        kind: '超分',
        sourcePath: img.path,
        scaleLabel: 'x$scale',
        stripped: result.stripped,
        steps: img.steps,
        cfg: img.cfg,
        title: img.title,
      );
      _autoUpN.value = (stage: '完成', percent: 1);
      if (mounted) {
        setState(() {
          _images.add(up);
          _current = _images.length - 1;
          _coalesceKey++;
        });
      }
      _ambientPath = null;
      _updateAmbient();
      await _saveIndex();
      AppLog.instance.info('自动超分',
          '成功 ${model.label} x$scale 擦除=$strip 检测=${result.check?.summary ?? '未擦除'} 输出=${result.outputPath}');
      if (strip && result.check != null && !result.check!.passed) {
        _toast(result.check!.summary);
      }
      // 完成凝聚短暂停留后收起进程胶囊
      await Future<void>.delayed(const Duration(milliseconds: 450));
      return true;
    } catch (e) {
      await sub.cancel();
      if (_autoUpCancel) {
        AppLog.instance.warn('自动超分', '用户取消，原图保留');
        _toast('已取消自动超分，原图保留');
      } else {
        AppLog.instance.error('自动超分', '失败 $e（原图保留）');
        _toast('自动超分失败，原图保留');
      }
      return false;
    } finally {
      _autoUpscaling = false;
      _autoUpN.value = null;
    }
  }

  /// 长按生成按钮：选批量张数，费用总额先确认。
  Future<void> _openBatchSheet({BuildContext? sheetContext}) async {
    if (_generating) return;
    var count = 2;
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('批量生成（顺序单图）',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              const Text('一张一张顺序请求，每张间隔至少 2 秒，绝不并发',
                  style: TextStyle(color: kGray, fontSize: 13)),
              const SizedBox(height: 16),
              Wrap(spacing: 8, children: [
                for (final n in [2, 4, 8])
                  ChoiceChip(
                    label: Text('$n 张'),
                    selected: count == n,
                    selectedColor: kBlue.withOpacity(0.10),
                    backgroundColor: Colors.white,
                    side: BorderSide(
                        color: count == n
                            ? kBlue.withOpacity(0.30)
                            : AppColors.line),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(99)),
                    labelStyle: TextStyle(
                        fontSize: 12.5,
                        fontWeight:
                            count == n ? FontWeight.w600 : FontWeight.w500,
                        color: count == n ? kBlue : kGray),
                    onSelected: (_) => setSheet(() => count = n),
                  ),
              ]),
              const SizedBox(height: 14),
              Row(children: [
                const Text('自定义', style: TextStyle(fontSize: 14)),
                Expanded(
                  child: Slider(
                    value: count.toDouble(),
                    min: 2,
                    max: 20,
                    divisions: 18,
                    activeColor: kBlue,
                    label: '$count 张',
                    onChanged: (v) => setSheet(() => count = v.round()),
                  ),
                ),
                Text('$count 张',
                    style: const TextStyle(
                        color: kBlue, fontWeight: FontWeight.w600)),
              ]),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _inQuota && _activeRefCount == 0
                      ? '费用预览：额度内约 −${(0.06 * count).toStringAsFixed(2)}%（共 $count 张）'
                      : '费用预览：约 −${_costAnlas * count} Anlas（每张约 −$_costAnlas，共 $count 张）',
                  style: const TextStyle(fontSize: 13.5, color: kInk),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: kBlue),
                  onPressed: () => Navigator.pop(context, count),
                  child: Text('确认生成 $count 张'),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
    if (picked != null && picked > 1) {
      _generate(batch: picked, sheetContext: sheetContext);
    }
  }

  /// 提取当前图色调并平滑过渡氛围（切图/生成完成时调用）。
  void _updateAmbient() {
    final img = _currentImage;
    if (!_settings.ambientTint || img == null) {
      if (_ambient != AmbientTone.neutral && mounted) {
        _ambient = AmbientTone.neutral;
      }
      _ambientPath = null;
      return;
    }
    if (_ambientPath == img.path) return;
    _ambientPath = img.path;
    AmbientTone.extract(img.path).then((tone) {
      if (mounted && _ambientPath == img.path) {
        _ambient = tone; // 只刷新胶囊/操作台/氛围罩颜色层
      }
    });
  }

  void _selectImage(int index) {
    if (_images.isEmpty) return;
    _resetZoom();
    setState(() {
      _current = index.clamp(0, _images.length - 1);
      if (!_seedLocked) _seed = _images[_current].seed;
    });
    _updateAmbient();
  }

  /// 沉浸模式双指捏合缩放包裹。
  /// 关键修复：InteractiveViewer 不再随 _zoomedN 重建、panEnabled 不中途切换
  /// （旧写法在手势进行中重建 viewer 会打断其手势状态，导致卡死动不了）；
  /// 未放大时单指横滑在手势结束时按速度翻历史，放大后单指拖动平移。
  Widget _zoomWrap(Widget child) {
    if (!_immersive) return child;
    return InteractiveViewer(
      transformationController: _zoomCtl,
      minScale: 1,
      maxScale: 4,
      panEnabled: true,
      scaleEnabled: true,
      boundaryMargin: const EdgeInsets.all(80),
      onInteractionUpdate: (_) {
        // 只更新状态通知，不重建 viewer；异常矩阵立即复位
        final scale = _zoomCtl.value.getMaxScaleOnAxis();
        if (!scale.isFinite || scale <= 0) {
          AppLog.instance.warn('沉浸', '缩放中矩阵异常 scale=$scale，已复位');
          _resetZoom();
          return;
        }
        final z = scale > 1.02;
        if (z != _zoomedN.value) _zoomedN.value = z;
      },
      onInteractionEnd: (d) {
        final scale = _zoomCtl.value.getMaxScaleOnAxis();
        if (!scale.isFinite || scale <= 1.02) {
          // 未放大：单指快速横滑翻历史，其余情况复位
          final vx = d.velocity.pixelsPerSecond.dx;
          _resetZoom();
          if (d.pointerCount == 1 && vx < -500) {
            _selectImage(_current + 1);
          } else if (d.pointerCount == 1 && vx > 500) {
            _selectImage(_current - 1);
          }
        } else {
          _clampZoom();
        }
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final img = _currentImage;
    return PopScope(
      // 沉浸模式下系统返回键先退出沉浸，永远有退路
      canPop: !_immersive && !_galleryVisible && !_exploreVisible,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_exploreVisible) {
          setState(() => _exploreVisible = false);
        } else if (_galleryVisible) {
          setState(() => _galleryVisible = false);
        } else {
          _exitImmersive('返回键');
        }
      },
      child: Scaffold(
        body: Stack(
          children: [
            // 氛围背景：当前图模糊放大
            Positioned.fill(
              child: img == null
                  ? Container(color: kCard)
                  : RepaintBoundary(
                      child: ImageFiltered(
                        imageFilter:
                            ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                        child: Image.file(File(img.path),
                            fit: BoxFit.cover, cacheWidth: 360),
                      ),
                    ),
            ),
            Positioned.fill(
              child: ValueListenableBuilder<Color>(
                valueListenable: _ambientN,
                builder: (c, tone, _) => AnimatedContainer(
                  duration: const Duration(milliseconds: 600),
                  curve: AppMotion.ease,
                  color: AmbientTone.wash(tone),
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  if (!_immersive)
                    RepaintBoundary(
                      child: ValueListenableBuilder<Color>(
                        valueListenable: _ambientN,
                        builder: (c, tone, _) => _topBar(tone),
                      ),
                    ),
                  // 为悬浮的生成分辨率/种子胶囊预留条带，主图不再被顶部 UI 压住
                  if (!_immersive) const SizedBox(height: 34),
                  Expanded(
                    child: LayoutBuilder(builder: (c, cons) {
                      _zoomViewport = cons.biggest;
                      return GestureDetector(
                        // opaque：空白区域点按也能命中退出（旧 deferToChild 在图被
                        // 平移走后空白处点按不命中，是退不出去的原因之一）
                        behavior: HitTestBehavior.opaque,
                        // 沉浸时不注册横拖/长按，避免与缩放平移抢手势竞技场；
                        // 翻历史改由 InteractiveViewer 手势结束速度判定
                        onHorizontalDragEnd: _immersive
                            ? null
                            : (d) {
                                final v = d.primaryVelocity ?? 0;
                                if (v < -200) _selectImage(_current + 1);
                                if (v > 200) _selectImage(_current - 1);
                              },
                        onTap: () {
                          if (img == null) return;
                          if (_immersive) {
                            _exitImmersive('点按');
                          } else {
                            _enterImmersive();
                          }
                        },
                        // 双击放大/还原仅沉浸模式启用，非沉浸单击进沉浸不延迟
                        onDoubleTapDown: _immersive
                            ? (d) => _doubleTapPos = d.localPosition
                            : null,
                        onDoubleTap: _immersive
                            ? () {
                                if (_zoomedN.value) {
                                  _resetZoom();
                                } else {
                                  const scale = 2.5;
                                  final t = _doubleTapPos;
                                  _zoomCtl.value = Matrix4.identity()
                                    ..translate(-t.dx * (scale - 1),
                                        -t.dy * (scale - 1))
                                    ..scale(scale);
                                  _clampZoom(); // 钳制平移，图不被推出屏外
                                  AppLog.instance.info('沉浸', '双击放大 2.5 倍');
                                }
                              }
                            : null,
                        onLongPress: _immersive
                            ? null
                            : () {
                                if (img != null) _imageMenu(img);
                              },
                        child: Center(
                          child: img == null && _generating
                              ? _emptyCoalesce()
                              : img == null
                                  ? Padding(
                                      padding: const EdgeInsets.all(24),
                                      child: _settings.showMascot
                                          ? const MascotEmpty(
                                              text:
                                                  '还没有图片\n在设置里录入 Token 后点生成',
                                              height: 300)
                                          : const Text(
                                              '还没有图片\n在设置里录入 Token 后点生成',
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                  color: kGray, fontSize: 15),
                                            ),
                                    )
                                  : _zoomWrap(_mainImageBox(img, cons)),
                        ),
                      );
                    }),
                  ),
                  if (!_immersive) _infoRow(),
                  if (!_immersive && _settings.showDots)
                    ValueListenableBuilder<double>(
                      valueListenable: _scrubPosN,
                      builder: (c, _, __) => _dots(),
                    ),
                  if (!_immersive)
                    RepaintBoundary(
                      child: ValueListenableBuilder<Color>(
                        valueListenable: _ambientN,
                        builder: (c, tone, _) => _bottomBar(tone),
                      ),
                    ),
                ],
              ),
            ),
            // 生图分辨率小胶囊：悬浮在左上模型胶囊正下方，不占布局不挤主图
            if (!_immersive)
              Positioned(
                left: 16,
                top: MediaQuery.of(context).padding.top + 58,
                child: ValueListenableBuilder<Color>(
                  valueListenable: _ambientN,
                  builder: (c, tone, _) => Pressable(
                    key: _resolutionKey,
                    onTap: _pickSize,
                    child: Frosted(
                      blur: 8,
                      color: AmbientTone.capsule(tone),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                          color: const Color(0x8CFFFFFF), width: 0.5),
                      shadows: _capsuleShadow,
                      child: Container(
                        height: 24,
                        padding: const EdgeInsets.fromLTRB(9, 0, 5, 0),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Text('生成',
                              style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.4,
                                  color: AppColors.ink2)),
                          const SizedBox(width: 5),
                          Text('$_width×$_height',
                              style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                  fontFeatures: [
                                    FontFeature.tabularFigures()
                                  ])),
                          const Icon(Icons.unfold_more_rounded,
                              size: 13, color: AppColors.ink3),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            if (!_immersive)
              Positioned(
                right: 16,
                top: MediaQuery.of(context).padding.top + 58,
                child: ValueListenableBuilder<Color>(
                  valueListenable: _ambientN,
                  builder: (c, tone, _) => Frosted(
                    blur: 8,
                    color: AmbientTone.capsule(tone),
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(
                        color: const Color(0x8CFFFFFF), width: 0.5),
                    shadows: _capsuleShadow,
                    child: Container(
                      height: 24,
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            setState(() => _seedLocked = !_seedLocked);
                            _saveIndex();
                            _toast(_seedLocked ? '种子已锁定' : '种子已解锁');
                          },
                          onLongPress: _editSeed,
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(
                                _seedLocked
                                    ? Icons.lock
                                    : Icons.lock_open_outlined,
                                size: 12,
                                color:
                                    _seedLocked ? kBlue : AppColors.ink3),
                            const SizedBox(width: 4),
                            Text('$_seed',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: _seedLocked ? kBlue : kGray,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures()
                                    ])),
                          ]),
                        ),
                        if (_currentImage != null) ...[
                          const SizedBox(width: 8),
                          Text(
                              '${_currentImage!.width}×${_currentImage!.height}',
                              style: const TextStyle(
                                  fontSize: 11,
                                  color: kGray,
                                  fontFeatures: [
                                    FontFeature.tabularFigures()
                                  ])),
                        ],
                      ]),
                    ),
                  ),
                ),
              ),
            // 水苍玉 Q 版小人：常驻右下画廊键上方；返回图库入口出现时上移错位共存，不隐藏
            if (!_immersive && _settings.showMascot && !_funcOpen)
              Positioned(
                right: 6,
                bottom: 132,
                child: MascotCompanion(mood: _mascotMood),
              ),
            // 保活层：首次打开才建，之后只切显隐，状态不丢不重载
            if (_galleryPageCache != null)
              Positioned.fill(
                child: Offstage(
                  offstage: !_galleryVisible,
                  child: TickerMode(
                      enabled: _galleryVisible, child: _galleryPageCache!),
                ),
              ),
            if (_explorePageCache != null)
              Positioned.fill(
                child: Offstage(
                  offstage: !_exploreVisible,
                  child: TickerMode(
                      enabled: _exploreVisible, child: _explorePageCache!),
                ),
              ),
            if (_funcOpen) _funcOverlay(),
            // 沉浸模式保底关闭钮：放大态也常驻可见可点
            if (_immersive)
              Positioned(
                right: 16,
                top: MediaQuery.of(context).padding.top + 12,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: _zoomedN,
                    builder: (c, zoomed, _) => zoomed
                        ? Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                AppLog.instance.info('沉浸', '点按还原钮复位缩放');
                                _resetZoom();
                              },
                              child: Container(
                                height: 38,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: const Color(0xD9FFFFFF),
                                  borderRadius: BorderRadius.circular(99),
                                  boxShadow: AppShadow.md,
                                ),
                                child: const Text('还原',
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: kInk)),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _exitImmersive('关闭钮'),
                    child: Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xD9FFFFFF),
                        shape: BoxShape.circle,
                        boxShadow: AppShadow.md,
                      ),
                      child: const Icon(Icons.close, size: 19, color: kInk),
                    ),
                  ),
                ]),
              ),
          ],
        ),
      ),
    );
  }

  static const List<BoxShadow> _capsuleShadow = [
    BoxShadow(color: Color(0x12000000), blurRadius: 20, offset: Offset(0, 6)),
  ];

  Widget _capsule(
      {required Widget child, VoidCallback? onTap, Key? key, Color? tint}) {
    return Pressable(
      key: key,
      onTap: onTap,
      child: Frosted(
        blur: 8,
        color: tint ?? const Color(0xE0FFFFFF),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0x8CFFFFFF), width: 0.5),
        shadows: _capsuleShadow,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: child)),
        ),
      ),
    );
  }

  Widget _badge(String text) {
    return Container(
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: kBlue.withOpacity(0.09),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Center(
        child: Text(text,
            style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.1,
                color: AppColors.blueQuota,
                fontFeatures: [FontFeature.tabularFigures()])),
      ),
    );
  }

  Widget _topBar(Color tone) {
    final capsuleTint = AmbientTone.capsule(tone);
    final sub = _sub;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: _capsule(
              tint: capsuleTint,
              key: _modelCapsuleKey,
              onTap: _pickModel,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(_model.label,
                    style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: AppColors.ink)),
                const SizedBox(width: 3),
                const Icon(Icons.keyboard_arrow_down_rounded,
                    size: 15, color: AppColors.ink3),
              ]),
            ),
          ),
          const SizedBox(width: 8),
          if (_model.isV5 && _settings.showQuota) ...[
            Expanded(
              child: _capsule(
                tint: capsuleTint,
                onTap: _openAccount,
                child: sub == null
                    ? const Text('V5 —',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink2))
                    : IntrinsicWidth(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(mainAxisSize: MainAxisSize.min, children: [
                              const Text('V5',
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.4,
                                      color: AppColors.ink2)),
                              const SizedBox(width: 4),
                              Text(
                                  '${sub.usagePercent.toStringAsFixed(sub.usagePercent % 1 == 0 ? 0 : 1)}%',
                                  style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.2,
                                      color: AppColors.blueQuota,
                                      fontFeatures: [
                                        FontFeature.tabularFigures()
                                      ])),
                              if (sub.purchasedPercent > 0) ...[
                                const SizedBox(width: 5),
                                _badge(
                                    '+${sub.purchasedPercent.toStringAsFixed(0)}%'),
                              ],
                            ]),
                            const SizedBox(height: 4),
                            LinearProgressIndicator(
                              value: (sub.usagePercent / 100).clamp(0.02, 1),
                              minHeight: 2.5,
                              backgroundColor: const Color(0x24787880),
                              color: AppColors.blueQuota,
                              borderRadius: BorderRadius.circular(99),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: _capsule(
              tint: capsuleTint,
              onTap: _openAccount,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.auto_awesome, size: 13, color: kBlue),
                const SizedBox(width: 5),
                Text(
                  _token == null || _token!.isEmpty
                      ? '未登录'
                      : sub == null
                          ? (_loadingSub
                              ? '查询中…'
                              : _subError != null
                                  ? '查询失败'
                                  : '—')
                          : '${sub.anlas}',
                  style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                      color: AppColors.ink,
                      fontFeatures: [FontFeature.tabularFigures()]),
                ),
                if (_inQuota) ...[
                  const SizedBox(width: 5),
                  _badge('额度内'),
                ],
              ]),
            ),
          ),
          const SizedBox(width: 8),
          Pressable(
            onTap: _openSettings,
            child: Frosted(
              blur: 8,
              color: capsuleTint,
              borderRadius: const BorderRadius.all(Radius.circular(20)),
              border: Border.all(color: const Color(0x8CFFFFFF), width: 0.5),
              shadows: _capsuleShadow,
              child: const SizedBox(
                width: 40,
                height: 40,
                child: Icon(Icons.settings_outlined,
                    size: 18, color: AppColors.ink2),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 主图容器：宽高比流体过渡。生成中以目标分辨率比例为终点，
  /// 竖图切横图分辨率生下一张时容器平滑变形（尺寸/圆角/阴影随动），
  /// 凝聚帧在变形中的容器里呈现，不再完成瞬间跳变。
  /// 只重建这一小棵子树（Tween 局部刷新），氛围背景独立 RepaintBoundary。
  Widget _mainImageBox(GenImage img, BoxConstraints cons) {
    final targetAspect = _generating
        ? _width / _height
        : (img.height > 0 ? img.width / img.height : _width / _height);
    final availW = (cons.maxWidth - 32).clamp(80.0, double.infinity);
    final availH = (cons.maxHeight - 16).clamp(80.0, double.infinity);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: targetAspect),
      duration: const Duration(milliseconds: 560),
      curve: AppMotion.ease,
      builder: (c, aspect, child) {
        var w = availW;
        var h = w / aspect;
        if (h > availH) {
          h = availH;
          w = h * aspect;
        }
        return Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x24000000),
                  blurRadius: 28,
                  offset: Offset(0, 12)),
            ],
          ),
          child: RepaintBoundary(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: child,
            ),
          ),
        );
      },
      child: _coalesceImage(img),
    );
  }

  /// 生成凝聚成形：等待时模糊色块渐进清晰+光泽扫过；
  /// 完成时新图去模糊凝聚呈现。模糊只作用于小图层，保 120Hz。
  Widget _coalesceImage(GenImage img) {
    final base = Image.file(File(img.path),
        fit: BoxFit.cover, cacheWidth: 1080, errorBuilder: (c, e, st) {
      AppLog.instance.error('主页', '图片加载失败 ${img.path} $e');
      return Container(
        color: kCard,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: const Text('这张图片文件损坏或为空\n重新生成一张即可\n详情见设置→日志',
            textAlign: TextAlign.center,
            style: TextStyle(color: kGray, fontSize: 14)),
      );
    });
    if (_autoUpscaling) {
      // 生成凝聚完成 → 自动超分：原图保持清晰，光泽随推理进度扫过，
      // 底部进程胶囊显示阶段（推理/擦除/验证）+ 百分比 + 细进度线，可取消。
      return ValueListenableBuilder<({String stage, double percent})?>(
        valueListenable: _autoUpN,
        builder: (c, up, _) {
          final stage = up?.stage ?? '准备';
          final pct = up?.percent ?? -1;
          final p = pct < 0 ? 0.0 : pct.clamp(0.0, 1.0);
          return Stack(fit: StackFit.passthrough, children: [
            base,
            Positioned.fill(child: _sheen(p)),
            Positioned(
              left: 0,
              right: 0,
              bottom: 14,
              child: Center(
                child: Frosted(
                  blur: 8,
                  color: const Color(0xF0FFFFFF),
                  borderRadius: BorderRadius.circular(99),
                  shadows: AppShadow.md,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: kBlue),
                      ),
                      const SizedBox(width: 8),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        child: Text(
                          pct >= 0
                              ? '自动超分 · $stage ${(p * 100).toStringAsFixed(0)}%'
                              : '自动超分 · $stage中',
                          key: ValueKey(stage),
                          style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.2,
                              color: kInk,
                              fontFeatures: [FontFeature.tabularFigures()]),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 64,
                        child: LinearProgressIndicator(
                          value: pct >= 0 ? p : null,
                          minHeight: 3,
                          backgroundColor: AppColors.fill,
                          color: kBlue,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      const SizedBox(width: 5),
                      GestureDetector(
                        onTap: _cancelGenerate,
                        child: Container(
                          width: 24,
                          height: 24,
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                              color: AppColors.fill, shape: BoxShape.circle),
                          child:
                              const Icon(Icons.close, size: 14, color: kGray),
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ]);
        },
      );
    }
    if (_generating) {
      return ValueListenableBuilder<int>(
        valueListenable: _genStepN,
        builder: (c, step, _) {
          final p = _steps == 0 ? 0.0 : (step / _steps).clamp(0.0, 1.0);
          final sigma = 12 * (1 - p) + 2; // 模糊半径封顶降载，120Hz 下逐帧重算大半径最贵
          return Stack(fit: StackFit.passthrough, children: [
            base,
            Positioned.fill(
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: sigma),
                duration: const Duration(milliseconds: 350),
                curve: AppMotion.ease,
                builder: (c, s, child) => ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: s, sigmaY: s),
                  child: child,
                ),
                child: Transform.scale(
                  scale: 1.03 - 0.03 * p,
                  child: ValueListenableBuilder<Uint8List?>(
                    valueListenable: _streamFrameN,
                    builder: (c, frame, _) => frame != null
                        ? Image.memory(frame,
                            fit: BoxFit.cover,
                            cacheWidth: 720,
                            gaplessPlayback: true)
                        : Image.file(File(img.path),
                            fit: BoxFit.cover, cacheWidth: 360),
                  ),
                ),
              ),
            ),
            Positioned.fill(child: _sheen(p)),
          ]);
        },
      );
    }
    // 完成凝聚：blur 24→0、scale 1.04→1，700ms 流体曲线
    return TweenAnimationBuilder<double>(
      key: ValueKey('coalesce-$_coalesceKey-${img.path}'),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 700),
      curve: AppMotion.ease,
      builder: (c, t, child) {
        if (t >= 1) return child!;
        final sigma = 24 * (1 - t);
        return ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: Transform.scale(scale: 1.04 - 0.04 * t, child: child),
        );
      },
      child: base,
    );
  }

  /// 光泽扫过：随生成进度横移的柔光带。
  Widget _sheen(double p) {
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment(-1.6 + 3.2 * p, -0.6),
            end: Alignment(-0.6 + 3.2 * p, 0.6),
            colors: [
              Colors.white.withOpacity(0),
              Colors.white.withOpacity(0.20),
              Colors.white.withOpacity(0),
            ],
          ),
        ),
      ),
    );
  }

  /// 无图生成中：氛围色块凝聚占位。
  Widget _emptyCoalesce() {
    return ValueListenableBuilder<int>(
      valueListenable: _genStepN,
      builder: (c, step, _) {
        final p = _steps == 0 ? 0.0 : (step / _steps).clamp(0.0, 1.0);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: _width / _height),
            duration: const Duration(milliseconds: 560),
            curve: AppMotion.ease,
            builder: (c, aspect, child) =>
                AspectRatio(aspectRatio: aspect, child: child),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Stack(fit: StackFit.expand, children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 600),
                  color: Color.lerp(AmbientTone.neutral, _ambient, 0.7),
                ),
                ValueListenableBuilder<Uint8List?>(
                  valueListenable: _streamFrameN,
                  builder: (c, frame, _) => frame == null
                      ? const SizedBox.shrink()
                      : Image.memory(frame,
                          fit: BoxFit.cover,
                          cacheWidth: 720,
                          gaplessPlayback: true),
                ),
                Positioned.fill(child: _sheen(p)),
                Center(
                  child: Text('凝聚中 $step/$_steps',
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.2,
                          color: AppColors.ink2)),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _infoRow() {
    final img = _currentImage;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 96, 0),
      child: Row(
        children: [
          if (img != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                setState(() => img.favorite = !img.favorite);
                _saveIndex();
                _toast(img.favorite ? '已收藏' : '已取消收藏');
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: img.favorite
                      ? kBlue.withOpacity(0.10)
                      : Colors.white.withOpacity(0.65),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                      color: img.favorite
                          ? kBlue.withOpacity(0.30)
                          : AppColors.line),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                      img.favorite
                          ? Icons.favorite
                          : Icons.favorite_border,
                      size: 15,
                      color: img.favorite ? kBlue : kGray),
                  const SizedBox(width: 4),
                  Text(img.favorite ? '已收藏' : '收藏',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: img.favorite ? kBlue : kInk)),
                ]),
              ),
            ),
          if (img != null) const SizedBox(width: 8),
          Expanded(
            child: Text(
              img == null ? '创作' : '${img.kind} · ${img.modelLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.125,
                  color: kInk),
            ),
          ),
        ],
      ),
    );
  }
  Widget _dots() {
    if (_images.length < 2) return const SizedBox(height: 30);
    // 圆点窗口（默认 5）：随当前图滑动，当前胶囊尽量居中，
    // 两端还有更多图时边缘小点缩小渐隐提示可继续滑。
    final win = min(_settings.dotsWindow, _images.length);
    final start = max(0, min(_current - win ~/ 2, _images.length - win));
    final end = start + win;
    final preview = _scrubPos.round().clamp(0, _images.length - 1);
    return SizedBox(
      height: 30,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              // 点按圆点跳图：按窗口内相对位置映射
              final box = context.findRenderObject() as RenderBox?;
              if (box == null) return;
              final count = end - start;
              final rowWidth = count * 16.0 + 66; // 圆点组 + 12 间距 + 54 计数
              final left = (box.size.width - rowWidth) / 2;
              final idx = start +
                  ((d.localPosition.dx - left) / 16)
                      .floor()
                      .clamp(0, count - 1);
              _selectImage(idx);
            },
            onLongPressStart: (d) {
              setState(() {
                _scrubbing = true;
                _scrubStartX = d.localPosition.dx;
                _scrubStartIndex = _current;
                _scrubPos = _current.toDouble();
              });
            },
            onLongPressMoveUpdate: (d) {
              // 16px 切一张；越界橡皮筋（只计 22% 并封顶），拖回立即跟随
              var pos =
                  _scrubStartIndex + (d.localPosition.dx - _scrubStartX) / 16;
              final maxPos = (_images.length - 1).toDouble();
              if (pos < 0) pos = max(pos * 0.22, -0.9);
              if (pos > maxPos) {
                pos = min(maxPos + (pos - maxPos) * 0.22, maxPos + 0.9);
              }
              final idx = pos.round().clamp(0, _images.length - 1);
              _scrubPos = pos; // 局部通知
              if (idx != _current) {
                _selectImage(idx);
                HapticFeedback.selectionClick();
              }
            },
            onLongPressEnd: (_) {
              // 松手吸附当前预览图，不复原
              setState(() => _scrubbing = false);
              _selectImage(preview);
            },
            onLongPressCancel: () => setState(() => _scrubbing = false),
            child: SizedBox(
              height: 30,
              width: double.infinity,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = start; i < end; i++)
                    SizedBox(
                      width: 16,
                      child: Center(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 480),
                          curve: AppMotion.fluidSpring,
                          width: i == _current
                              ? 18
                              : ((i == start && start > 0) ||
                                      (i == end - 1 &&
                                          end < _images.length))
                                  ? 4
                                  : 6,
                          height: i == _current
                              ? 6
                              : ((i == start && start > 0) ||
                                      (i == end - 1 &&
                                          end < _images.length))
                                  ? 4
                                  : 6,
                          decoration: BoxDecoration(
                            color: i == _current
                                ? (_scrubbing ? kBlue : kInk)
                                : ((i == start && start > 0) ||
                                        (i == end - 1 &&
                                            end < _images.length))
                                    ? const Color(0x471D1D1F)
                                    : const Color(0x8C1D1D1F),
                            borderRadius: BorderRadius.circular(99),
                            boxShadow: i == _current && _scrubbing
                                ? [
                                    BoxShadow(
                                        color: kBlue.withOpacity(0.38),
                                        blurRadius: 18,
                                        offset: const Offset(0, 6))
                                  ]
                                : null,
                          ),
                        ),
                      ),
                    ),
                  // 计数与圆点组留足间距（当前胶囊 18 宽会溢出 16 槽位），固定宽度防跳动
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 54,
                    child: Text('${_current + 1} / ${_images.length}',
                        style: TextStyle(
                            fontSize: 10.5,
                            fontWeight:
                                _scrubbing ? FontWeight.w600 : FontWeight.w400,
                            color: _scrubbing ? kBlue : kGray,
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ])),
                  ),
                ],
              ),
            ),
          ),
          if (_scrubbing)
            Positioned(
              bottom: 38,
              child: Frosted(
                blur: 8,
                color: const Color(0xEBFFFFFF),
                borderRadius: BorderRadius.circular(16),
                shadows: AppShadow.md,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(7, 7, 13, 7),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(File(_images[preview].path),
                          width: 42,
                          height: 52,
                          fit: BoxFit.cover,
                          cacheWidth: 126),
                    ),
                    const SizedBox(width: 10),
                    Text('${preview + 1}',
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: kInk,
                            fontFeatures: [FontFeature.tabularFigures()])),
                    Text(' / ${_images.length}',
                        style: const TextStyle(
                            fontSize: 11,
                            color: kGray,
                            fontFeatures: [FontFeature.tabularFigures()])),
                  ]),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _generateButton({double height = 56, BuildContext? sheetContext}) {
    return ValueListenableBuilder<int>(
      valueListenable: _genStepN,
      builder: (c, _, __) =>
          ValueListenableBuilder<({String stage, double percent})?>(
              valueListenable: _autoUpN,
              builder: (c, ___, ____) => _generateButtonInner(
                  height: height, sheetContext: sheetContext)),
    );
  }

  Widget _generateButtonInner(
      {double height = 56, BuildContext? sheetContext}) {
    final batchLabel = _batchTotal > 1 ? ' $_batchIndex/$_batchTotal' : '';
    final up = _autoUpN.value;
    final label = _genDoneFlash
        ? '完成'
        : _autoUpscaling
            ? '自动超分 · ${up?.stage ?? '准备'}${(up?.percent ?? -1) >= 0 ? ' ${(up!.percent * 100).toStringAsFixed(0)}%' : ''}$batchLabel'
            : _generating
                ? '生成中 $_genStep/$_steps$batchLabel'
                : _img2img != null
                    ? '图生图'
                    : '生成';
    final cancelMode = _settings.cancelMode;
    return GestureDetector(
      onTap: () {
        if (_generating) {
          // 取消方式由设置决定：点按整钮 / 显示取消文字时点按取消；
          // 长按模式下点按不取消，防误触。
          if (cancelMode != CancelMode.longPress) _cancelGenerate();
        } else {
          _generate(sheetContext: sheetContext);
        }
      },
      onLongPress: () {
        if (_generating) {
          if (cancelMode == CancelMode.longPress) _cancelGenerate();
        } else {
          _openBatchSheet(sheetContext: sheetContext);
        }
      },
      child: Container(
        height: height,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0878E8), Color(0xFF0071E3)],
          ),
          borderRadius: BorderRadius.circular(height >= 56 ? 16 : 14),
          boxShadow: [
            BoxShadow(
                color: kBlue.withOpacity(0.26),
                blurRadius: 18,
                offset: const Offset(0, 6)),
          ],
        ),
        child: Stack(
          children: [
            Center(
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (_generating)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  ),
                if (_genDoneFlash)
                  const Icon(Icons.check, size: 18, color: Colors.white),
                if (_generating || _genDoneFlash) const SizedBox(width: 8),
                Text(label,
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: _generating ? 14 : 15.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: _generating ? 0.44 : 2.4)),
                if (_generating && cancelMode == CancelMode.showText) ...[
                  const SizedBox(width: 10),
                  GestureDetector(
                    onTap: _cancelGenerate,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.22),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Text('取消',
                          style: TextStyle(color: Colors.white, fontSize: 13)),
                    ),
                  ),
                ],
              ]),
            ),
            if (_generating)
              Positioned(
                left: 12,
                right: 12,
                bottom: 7,
                child: LinearProgressIndicator(
                  value: _autoUpscaling
                      ? ((up?.percent ?? -1) >= 0
                          ? up!.percent.clamp(0.0, 1.0)
                          : null)
                      : _steps == 0
                          ? 0
                          : _genStep / _steps,
                  minHeight: 3,
                  backgroundColor: Colors.white.withOpacity(0.25),
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(Color tone) {
    // A 方案两行操作台：第一行高频功能平铺直达 + 更多菜单，
    // 第二行提示词/生成/灵感图库/画廊；旧左下角展开按钮退场。
    final trayCount = ArtistTrayStore.instance.items.value.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
      child: Frosted(
        blur: 8,
        color: AmbientTone.dock(tone),
        borderRadius: BorderRadius.circular(20),
        shadows: AppShadow.md,
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                      child: _toolButton(
                          Icons.image_outlined,
                          _img2img != null ? '图生图·用' : '图生图',
                          _openImg2ImgPanel,
                          active: _img2img != null)),
                  const SizedBox(width: 5),
                  Expanded(
                      child: _toolButton(Icons.zoom_in, '超分',
                          () => _openUpscale(_currentImage))),
                  const SizedBox(width: 5),
                  Expanded(
                      child: _toolButton(
                          Icons.palette_outlined,
                          trayCount == 0 ? '画师托盘' : '托盘×$trayCount',
                          _openArtistTray,
                          active: trayCount > 0)),
                  const SizedBox(width: 5),
                  Expanded(
                      child: _toolButton(
                          _funcOpen ? Icons.close : Icons.more_horiz,
                          '更多',
                          () => setState(() => _funcOpen = !_funcOpen),
                          active: _funcOpen)),
                ],
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  Expanded(
                      child:
                          _dockButton(Icons.tune, '提示词', _openPromptSheet)),
                  const SizedBox(width: 5),
                  Expanded(flex: 3, child: _generateButton(height: 46)),
                  const SizedBox(width: 5),
                  Expanded(
                      child: _dockButton(
                          Icons.explore_outlined, '灵感图库', _openExplore)),
                  const SizedBox(width: 5),
                  Expanded(
                      child: _dockButton(
                          Icons.photo_library_outlined, '画廊', _openGallery)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolButton(IconData icon, String label, VoidCallback onTap,
      {bool active = false}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 40,
        decoration: BoxDecoration(
          color: active ? kBlue.withOpacity(0.13) : AppColors.fill,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 17, color: active ? kBlue : AppColors.ink2),
            const SizedBox(height: 2),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    color: active ? kBlue : kInk)),
          ],
        ),
      ),
    );
  }

  Widget _dockButton(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 46,
        decoration: BoxDecoration(
          color: AppColors.fill,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: AppColors.ink2),
            const SizedBox(height: 3),
            Text(label,
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.25,
                    color: kInk)),
          ],
        ),
      ),
    );
  }

  Widget _funcOverlay() {
    final items = <(IconData, String, VoidCallback)>[
      (
        Icons.person_search_outlined,
        _activeRefCount > 0 ? '精确参考 ×$_activeRefCount' : '精确参考',
        _openPrecisePanel
      ),
      (Icons.brush_outlined, '局部重绘', () => _openInpaint(_currentImage)),
      (Icons.bookmark_outline, '提示词预设', _openPresets),
    ];
    return Positioned.fill(
      child: GestureDetector(
        onTap: () => setState(() => _funcOpen = false),
        child: Container(
          color: const Color(0x211D1D1F),
          child: SafeArea(
            child: Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 14, bottom: 122),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < items.length; i++)
                      TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: Duration(milliseconds: 340 + i * 35),
                        curve: AppMotion.fluidSpring,
                        builder: (context, v, child) => Opacity(
                          opacity: v.clamp(0, 1),
                          child: Transform.translate(
                              offset: Offset(0, 24 * (1 - v)),
                              child: Transform.scale(
                                  scale: 0.76 + 0.24 * v,
                                  alignment: Alignment.bottomRight,
                                  child: child)),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: GestureDetector(
                            onTap: () {
                              setState(() => _funcOpen = false);
                              items[i].$3();
                            },
                            child: Frosted(
                              blur: 8,
                              color: const Color(0xE6FFFFFF),
                              borderRadius: BorderRadius.circular(99),
                              shadows: AppShadow.md,
                              child: Container(
                                constraints:
                                    const BoxConstraints(minHeight: 44),
                                padding: const EdgeInsets.fromLTRB(6, 5, 13, 5),
                                child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 32,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          color: kBlue.withOpacity(0.11),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(items[i].$1,
                                            size: 18, color: kBlue),
                                      ),
                                      const SizedBox(width: 9),
                                      Text(items[i].$2,
                                          style: const TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                              letterSpacing: -0.15,
                                              color: kInk)),
                                    ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _imageMenu(GenImage img) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(img.favorite ? Icons.favorite : Icons.favorite_border,
                color: kBlue),
            title: Text(img.favorite ? '取消收藏' : '收藏'),
            onTap: () {
              Navigator.pop(context);
              setState(() => img.favorite = !img.favorite);
              _saveIndex();
              _toast(img.favorite ? '已收藏' : '已取消收藏');
            },
          ),
          ListTile(
            leading: const Icon(Icons.zoom_in, color: kBlue),
            title: const Text('超分放大'),
            subtitle: const Text('本地 RealSR · 默认擦除元数据'),
            onTap: () {
              Navigator.pop(context);
              _openUpscale(img);
            },
          ),
          ListTile(
            leading: const Icon(Icons.brush_outlined, color: kBlue),
            title: const Text('局部重绘'),
            subtitle: const Text('涂抹选区后按提示词重绘'),
            onTap: () {
              Navigator.pop(context);
              _openInpaint(img);
            },
          ),
          const SizedBox(height: 10),
        ]),
      ),
    );
  }

  void _openUpscale(GenImage? img) {
    if (img == null) {
      _toast('先生成或选择一张图片');
      return;
    }
    final outDir = Directory('${_docsDir!.path}/images');
    outDir.createSync(recursive: true);
    final outputPath =
        '${outDir.path}/sr_${DateTime.now().millisecondsSinceEpoch}.png';
    showUpscaleSheet(
      context,
      inputPath: img.path,
      outputPath: outputPath,
      onDone: (result, model, scale, stripped) {
        final up = GenImage(
          path: result.outputPath,
          prompt: img.prompt,
          uc: img.uc,
          charPrompt: img.charPrompt,
          seed: img.seed,
          model: img.model,
          width: result.width > 0 ? result.width : img.width * scale,
          height: result.height > 0 ? result.height : img.height * scale,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          kind: '超分',
          sourcePath: img.path,
          scaleLabel: 'x$scale',
          stripped: stripped,
          steps: img.steps,
          cfg: img.cfg,
          title: img.title,
        );
        setState(() {
          _images.add(up);
          _current = _images.length - 1;
        });
        _saveIndex();
        _toast(result.check != null
            ? '超分完成 · ${result.check!.summary}'
            : '超分完成（${model.label} x$scale）');
      },
    );
  }

  void _openInpaint(GenImage? img) {
    if (img == null) {
      _toast('先生成或选择一张图片');
      return;
    }
    if (_token == null || _token!.isEmpty) {
      _toast('先在设置里录入 NovelAI Token');
      _openSettings();
      return;
    }
    showGeneralDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x40000000),
      transitionDuration: const Duration(milliseconds: 340),
      pageBuilder: (context, animation, secondary) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 44, 8, 8),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.panel),
          child: InpaintPage(
            imagePath: img.path,
            initialPrompt: _prompt.text,
            costText: '约 −18 Anlas · 顺序单图',
            isV5: _model.isV5,
            hasPreciseRefs: _activeRefCount > 0,
            onGenerate: (maskPng, prompt) =>
                _generateInpaint(img, maskPng, prompt),
          ),
        ),
      ),
      transitionBuilder: (context, animation, secondary, child) =>
          FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position:
              Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero)
                  .animate(CurvedAnimation(
                      parent: animation, curve: AppMotion.fluidSpring)),
          child: child,
        ),
      ),
    );
  }

  Future<void> _generateInpaint(
      GenImage img, Uint8List maskPng, String prompt) async {
    await _ensureNotifyPermission();
    if (_settings.backgroundGenerate) {
      await BackgroundGen.start('局部重绘中', '生成进行中，可切到后台或锁屏等待');
    }
    try {
      await _generateInpaintInner(img, maskPng, prompt);
    } catch (e) {
      if (_settings.notifyOnComplete && !_appForeground) {
        await BackgroundGen.notifyResult('局部重绘失败', '$e');
      }
      rethrow;
    } finally {
      await BackgroundGen.stop();
    }
  }

  Future<void> _generateInpaintInner(
      GenImage img, Uint8List maskPng, String prompt) async {
    final seed = _seedLocked ? _seed : _random.nextInt(4294967295);
    // V5 局部重绘与精确参考不兼容：重绘时不发送精确参考
    final bytes = await _api.generate(
      token: _token!,
      model: _model.id,
      prompt: prompt,
      negativePrompt: _uc.text,
      characterPrompt: _charPrompt.text,
      width: img.width,
      height: img.height,
      steps: _steps,
      scale: _cfg,
      sampler: _sampler,
      seed: seed,
      qualityTags: _quality,
      ucPreset: _ucPreset,
      inpaint: InpaintConfig(path: img.path, maskPng: maskPng, prompt: prompt),
    );
    final dir = Directory('${_docsDir!.path}/images');
    await dir.create(recursive: true);
    final file =
        File('${dir.path}/${DateTime.now().millisecondsSinceEpoch}.png');
    await file.writeAsBytes(bytes);
    final out = GenImage(
      path: file.path,
      prompt: prompt,
      uc: _uc.text,
      charPrompt: _charPrompt.text,
      seed: seed,
      model: _model.id,
      width: img.width,
      height: img.height,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      kind: '局部重绘',
      sourcePath: img.path,
      steps: _steps,
      cfg: _cfg,
    );
    _records.add(GenRecord(
      createdAt: out.createdAt,
      model: _model.id,
      costAnlas: 18,
      inQuota: false,
      feature: '局部重绘',
    ));
    if (mounted) {
      setState(() {
        _images.add(out);
        _current = _images.length - 1;
        _seed = seed;
      });
    }
    await _saveIndex();
    _refreshSub();
    if (mounted) {
      Navigator.pop(context); // 关闭重绘页回主页看结果（含自动超分进程动画）
      final auto = await _maybeAutoUpscale(out);
      _toast(auto ? '局部重绘完成 · 已自动超分' : '局部重绘完成');
      if (_settings.notifyOnComplete && !_appForeground) {
        await BackgroundGen.notifyResult(
            '局部重绘完成', auto ? '已自动超分，点按回到应用看图' : '点按回到应用看图',
            imagePath: _currentImage?.path ?? out.path);
      }
    }
  }

  /// 选图：相册或画廊，返回本地路径。
  Future<String?> _pickImagePath() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.photo_library_outlined, color: kBlue),
            title: const Text('从相册选择'),
            onTap: () => Navigator.pop(context, 'album'),
          ),
          ListTile(
            leading: const Icon(Icons.grid_view_outlined, color: kBlue),
            title: const Text('从画廊选择'),
            subtitle: Text('共 ${_images.length} 张'),
            onTap: () => Navigator.pop(context, 'gallery'),
          ),
          const SizedBox(height: 10),
        ]),
      ),
    );
    if (choice == 'album') {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
      return picked?.path;
    }
    if (choice == 'gallery') {
      if (_images.isEmpty) {
        _toast('画廊还没有图片');
        return null;
      }
      if (!mounted) return null;
      return showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
        builder: (context) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('从画廊选择',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.75,
                ),
                itemCount: _images.length,
                itemBuilder: (context, i) {
                  final img = _images[_images.length - 1 - i];
                  return GestureDetector(
                    onTap: () => Navigator.pop(context, img.path),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(File(img.path),
                          fit: BoxFit.cover, cacheWidth: 480),
                    ),
                  );
                },
              ),
            ]),
          ),
        ),
      );
    }
    return null;
  }

  void _openImg2ImgPanel() {
    showFrostedPanel(
      context,
      dragToClose: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheet) {
          final cfg = _img2img;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  const Text('图生图',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  if (cfg != null)
                    TextButton(
                      onPressed: () {
                        setState(() => _img2img = null);
                        setSheet(() {});
                        _toast('已移除参考图，恢复文生图');
                      },
                      child: const Text('移除'),
                    ),
                ]),
                const SizedBox(height: 14),
                GestureDetector(
                  onTap: () async {
                    final path = await _pickImagePath();
                    if (path != null) {
                      setState(() => _img2img = Img2ImgConfig(path: path));
                      setSheet(() {});
                    }
                  },
                  child: Container(
                    height: 150,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: kCard,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: cfg == null
                        ? const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.add_photo_alternate_outlined,
                                  size: 34, color: kBlue),
                              SizedBox(height: 8),
                              Text('选择参考图（相册 / 画廊）',
                                  style: TextStyle(color: kGray)),
                            ],
                          )
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Image.file(File(cfg.path),
                                fit: BoxFit.cover, cacheWidth: 720),
                          ),
                  ),
                ),
                if (cfg != null) ...[
                  const SizedBox(height: 16),
                  Row(children: [
                    const Text('强度',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 10),
                    for (final (label, v) in [
                      ('轻微', 0.35),
                      ('均衡', 0.55),
                      ('大改', 0.8)
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: GestureDetector(
                          onTap: () => setSheet(() => cfg.strength = v),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: (cfg.strength - v).abs() < 0.01
                                  ? kBlue.withOpacity(0.14)
                                  : kCard,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(label,
                                style: const TextStyle(fontSize: 12.5)),
                          ),
                        ),
                      ),
                    const Spacer(),
                    Text(cfg.strength.toStringAsFixed(2),
                        style: const TextStyle(color: kBlue)),
                  ]),
                  Slider(
                    value: cfg.strength,
                    min: 0.01,
                    max: 0.99,
                    activeColor: kBlue,
                    onChanged: (v) => setSheet(() => cfg.strength = v),
                  ),
                  Row(children: [
                    const Text('噪声',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text(cfg.noise.toStringAsFixed(2),
                        style: const TextStyle(color: kBlue)),
                  ]),
                  Slider(
                    value: cfg.noise,
                    min: 0,
                    max: 1,
                    activeColor: kBlue,
                    onChanged: (v) => setSheet(() => cfg.noise = v),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text('费用按 Anlas 计算 · $_costText',
                        style: const TextStyle(color: kGray, fontSize: 12.5)),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: kBlue,
                        minimumSize: const Size.fromHeight(48)),
                    onPressed: () {
                      setState(() {});
                      Navigator.pop(context);
                      _toast('图生图已启用，点生成按钮开始');
                    },
                    child: const Text('使用这张参考图'),
                  ),
                ],
              ]),
            ),
          );
        },
      ),
    );
  }

  void _openPrecisePanel() {
    showFrostedPanel(
      context,
      dragToClose: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheet) {
          final isV5 = _model.isV5;
          final maxRefs = isV5 ? 8 : 4;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.82),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      const Text('精确参考',
                          style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3)),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: kCard,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(isV5 ? 'V5 · 上限 8 张' : 'V4.5 · 上限 4 张',
                            style: const TextStyle(color: kGray, fontSize: 11)),
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: kBlue.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text('−${_activeRefCount * 5} Anlas/张',
                            style: const TextStyle(
                                color: kBlueDark,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFeatures: [FontFeature.tabularFigures()])),
                      ),
                    ]),
                    const SizedBox(height: 5),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text('每张参考图 5 Anlas（含 Opus），与生成费用叠加',
                          style: TextStyle(color: kGray, fontSize: 12)),
                    ),
                    const SizedBox(height: 14),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        children: [
                          for (var i = 0; i < _preciseRefs.length; i++)
                            _preciseCard(i, isV5, setSheet),
                          if (_preciseRefs.length < maxRefs)
                            GestureDetector(
                              onTap: () async {
                                final path = await _pickImagePath();
                                if (path != null) {
                                  setState(() =>
                                      _preciseRefs.add(PreciseRef(path: path)));
                                  setSheet(() {});
                                }
                              },
                              child: Container(
                                height: 46,
                                decoration: BoxDecoration(
                                  color: kBlue.withOpacity(0.05),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                      color: kBlue.withOpacity(0.30), width: 1),
                                ),
                                child: const Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.add, color: kBlue, size: 18),
                                    SizedBox(width: 5),
                                    Text('添加参考图',
                                        style: TextStyle(
                                            color: kBlueDark,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: kBlue,
                          minimumSize: const Size.fromHeight(48),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14))),
                      onPressed: () {
                        setState(() {});
                        Navigator.pop(context);
                      },
                      child: Text(_activeRefCount > 0
                          ? '已启用 $_activeRefCount 张参考'
                          : '完成'),
                    ),
                  ]),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _preciseCard(int i, bool isV5, StateSetter setSheet) {
    final r = _preciseRefs[i];
    final types = <(String, String)>[
      ('character', '角色'),
      ('style', '风格'),
      ('character&style', '角色与风格'),
      ('costume', '服装'),
    ];
    Widget valueBadge(String text) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: kBlue.withOpacity(0.10),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(text,
              style: const TextStyle(
                  color: kBlueDark,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()])),
        );
    Widget sliderRow({
      required String label,
      required double value,
      required double displayValue,
      required ValueChanged<double> onChanged,
    }) {
      return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Row(children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: kGray)),
          const Spacer(),
          valueBadge(displayValue.toStringAsFixed(2)),
        ]),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            activeTrackColor: kBlue,
            inactiveTrackColor: kBlue.withOpacity(0.16),
            thumbColor: Colors.white,
            overlayColor: kBlue.withOpacity(0.10),
          ),
          child: Slider(
            value: value.clamp(0, 1).toDouble(),
            min: 0,
            max: 1,
            onChanged: (v) => setSheet(() => onChanged(v)),
          ),
        ),
      ]);
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        // 头行：缩略图 + 编号/状态 + 小开关 + 删除
        Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.file(File(r.path),
                width: 44, height: 56, fit: BoxFit.cover, cacheWidth: 132),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('参考图 ${i + 1}',
                    style: const TextStyle(
                        fontSize: 14.5, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(r.enabled ? '已启用 · 生成时发送' : '已停用 · 不发送不收费',
                    style: const TextStyle(color: kGray, fontSize: 12)),
              ],
            ),
          ),
          IosSwitch(
            compact: true,
            value: r.enabled,
            onChanged: (v) => setSheet(() => r.enabled = v),
          ),
          const SizedBox(width: 2),
          GestureDetector(
            onTap: () {
              setState(() => _preciseRefs.removeAt(i));
              setSheet(() {});
            },
            child: Container(
              width: 32,
              height: 32,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.delete_outline, color: kGray, size: 17),
            ),
          ),
        ]),
        const SizedBox(height: 12),
        // 类型四选项等宽整齐排列
        Row(children: [
          for (var t = 0; t < types.length; t++) ...[
            if (t > 0) const SizedBox(width: 5),
            Expanded(
              child: GestureDetector(
                onTap: (!isV5 && types[t].$1 == 'costume')
                    ? () => _toast('服装参考是 V5 专属')
                    : () => setSheet(() => r.type = types[t].$1),
                child: Container(
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: r.type == types[t].$1
                        ? kBlue.withOpacity(0.12)
                        : Colors.white,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(
                      color: r.type == types[t].$1
                          ? kBlue.withOpacity(0.45)
                          : Colors.transparent,
                      width: 1,
                    ),
                  ),
                  child: Text(types[t].$2,
                      maxLines: 1,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: r.type == types[t].$1
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: (!isV5 && types[t].$1 == 'costume')
                              ? kGray.withOpacity(0.45)
                              : r.type == types[t].$1
                                  ? kBlueDark
                                  : kInk)),
                ),
              ),
            ),
          ],
        ]),
        const SizedBox(height: 12),
        if (isV5)
          // 非线性：滑杆中点对应强度 1
          sliderRow(
            label: '强度（0–5，1 为中点）',
            value:
                r.strength <= 1 ? r.strength / 2 : 0.5 + (r.strength - 1) / 8,
            displayValue: r.strength,
            onChanged: (v) => r.strength = v <= 0.5 ? v * 2 : 1 + (v - 0.5) * 8,
          )
        else ...[
          sliderRow(
            label: '强度（0–1）',
            value: r.strength.clamp(0, 1).toDouble(),
            displayValue: r.strength,
            onChanged: (v) => r.strength = v,
          ),
          sliderRow(
            label: '保真度',
            value: r.fidelity,
            displayValue: r.fidelity,
            onChanged: (v) => r.fidelity = v,
          ),
        ],
        if (isV5 && (r.type == 'character' || r.type == 'character&style'))
          Container(
            margin: const EdgeInsets.only(bottom: 4),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: SettingSwitchRow(
              compact: true,
              title: '优先同款服装',
              value: r.preferOutfit,
              onChanged: (v) => setSheet(() => r.preferOutfit = v),
            ),
          ),
      ]),
    );
  }

  Future<String> _saveRefBytes(Uint8List bytes, String name) async {
    final dir = Directory('${_docsDir!.path}/refs');
    await dir.create(recursive: true);
    final file =
        File('${dir.path}/${DateTime.now().millisecondsSinceEpoch}_$name');
    await file.writeAsBytes(bytes);
    return file.path;
  }

  Future<void> _pickModel() async {
    // 锚点：模型胶囊的屏幕位置，小窗从其下方流体弹出
    final box =
        _modelCapsuleKey.currentContext?.findRenderObject() as RenderBox?;
    final media = MediaQuery.of(context);
    Rect anchor = Rect.fromLTWH(14, media.padding.top + 10, 120, 44);
    if (box != null && box.hasSize) {
      anchor = box.localToGlobal(Offset.zero) & box.size;
    }
    final panelW = (media.size.width - 28).clamp(240.0, 272.0);
    final left = anchor.left.clamp(14.0, media.size.width - panelW - 14);
    final top = anchor.bottom + 10;
    // 缩放锚点：胶囊中心在小窗内的相对位置
    final alignX =
        (((anchor.center.dx - left) / panelW) * 2 - 1).clamp(-1.0, 1.0);
    final picked = await showGeneralDialog<ModelOption>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭模型选择',
      barrierColor: AppColors.ink.withOpacity(0.10),
      transitionDuration: const Duration(milliseconds: 340),
      transitionBuilder: (context, anim, secondary, child) {
        final curved =
            CurvedAnimation(parent: anim, curve: AppMotion.fluidSpring);
        return FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: AppMotion.ease),
          child: SlideTransition(
            position:
                Tween<Offset>(begin: const Offset(0, -0.03), end: Offset.zero)
                    .animate(curved),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.92, end: 1).animate(curved),
              alignment: Alignment(alignX, -1),
              child: child,
            ),
          ),
        );
      },
      pageBuilder: (context, anim, secondary) => Stack(children: [
        Positioned(
          left: left,
          top: top,
          width: panelW,
          child: _ModelPickerPanel(current: _model),
        ),
      ]),
    );
    if (picked != null && picked.id != _model.id) {
      setState(() => _model = picked);
      _persistParams();
    }
  }

  Future<void> _pickSize() async {
    // 锚点：模型胶囊下方的生图分辨率小胶囊，小窗从其下方流体长出（左对齐）
    final box = _resolutionKey.currentContext?.findRenderObject() as RenderBox?;
    final media = MediaQuery.of(context);
    Rect anchor = Rect.fromLTWH(16, media.padding.top + 58, 110, 24);
    if (box != null && box.hasSize) {
      anchor = box.localToGlobal(Offset.zero) & box.size;
    }
    final panelW = (media.size.width - 28).clamp(248.0, 288.0);
    final left = anchor.left.clamp(14.0, media.size.width - panelW - 14);
    final top = anchor.bottom + 8;
    final alignX =
        (((anchor.center.dx - left) / panelW) * 2 - 1).clamp(-1.0, 1.0);
    final picked = await showGeneralDialog<SizeOption>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭分辨率选择',
      barrierColor: AppColors.ink.withOpacity(0.10),
      transitionDuration: const Duration(milliseconds: 340),
      transitionBuilder: (context, anim, secondary, child) {
        final curved =
            CurvedAnimation(parent: anim, curve: AppMotion.fluidSpring);
        return FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: AppMotion.ease),
          child: SlideTransition(
            position:
                Tween<Offset>(begin: const Offset(0, -0.03), end: Offset.zero)
                    .animate(curved),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.92, end: 1).animate(curved),
              alignment: Alignment(alignX, -1),
              child: child,
            ),
          ),
        );
      },
      pageBuilder: (context, anim, secondary) => Stack(children: [
        Positioned(
          left: left,
          top: top,
          width: panelW,
          child: _SizePickerPanel(
              width: _width,
              height: _height,
              imageWidth: _currentImage?.width,
              imageHeight: _currentImage?.height),
        ),
      ]),
    );
    if (picked != null &&
        (picked.width != _width || picked.height != _height)) {
      // 同步参数页与成本预估：三者都读 _width/_height 同一状态
      setState(() {
        _width = picked.width;
        _height = picked.height;
      });
      _persistParams();
      HapticFeedback.selectionClick();
      _toast('生成分辨率 ${picked.label} ${picked.dims}');
    }
  }

  Future<void> _editSeed() async {
    final controller = TextEditingController(text: '$_seed');
    controller.selection =
        TextSelection(baseOffset: 0, extentOffset: controller.text.length);
    final result = await showGeneralDialog<int>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭种子设置',
      barrierColor: AppColors.ink.withOpacity(0.18),
      transitionDuration: const Duration(milliseconds: 320),
      transitionBuilder: (context, anim, secondary, child) {
        final curved =
            CurvedAnimation(parent: anim, curve: AppMotion.fluidSpring);
        return FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: AppMotion.ease),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1).animate(curved),
            child: child,
          ),
        );
      },
      pageBuilder: (context, anim, secondary) => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 36),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Frosted(
              blur: 6,
              color: const Color(0xF7FFFFFF),
              borderRadius: BorderRadius.circular(AppRadius.panel),
              border: Border.all(color: const Color(0x8CFFFFFF), width: 0.5),
              shadows: AppShadow.lg,
              child: Material(
                type: MaterialType.transparency,
                child: StatefulBuilder(builder: (context, setLocal) {
                  final valid = int.tryParse(controller.text.trim()) != null;
                  Widget ghostBtn(
                      IconData icon, String label, VoidCallback onTap) {
                    return Pressable(
                      onTap: onTap,
                      child: Container(
                        height: 36,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: AppColors.fill,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(icon, size: 15, color: AppColors.ink2),
                          const SizedBox(width: 5),
                          Text(label,
                              style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink)),
                        ]),
                      ),
                    );
                  }

                  return Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Row(children: [
                        const Text('种子',
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                                color: AppColors.ink)),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: _seedLocked
                                ? AppColors.blue.withOpacity(0.10)
                                : AppColors.fill,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(
                                _seedLocked
                                    ? Icons.lock_rounded
                                    : Icons.lock_open_rounded,
                                size: 11,
                                color: _seedLocked
                                    ? AppColors.blue
                                    : AppColors.ink3),
                            const SizedBox(width: 3),
                            Text(_seedLocked ? '已锁定' : '未锁定',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: _seedLocked
                                        ? AppColors.blue
                                        : AppColors.ink2)),
                          ]),
                        ),
                        const Spacer(),
                        Pressable(
                          onTap: () => Navigator.pop(context),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: const BoxDecoration(
                                color: AppColors.fill, shape: BoxShape.circle),
                            child: const Icon(Icons.close_rounded,
                                size: 15, color: AppColors.ink2),
                          ),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      TextField(
                        controller: controller,
                        autofocus: true,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                            color: AppColors.ink,
                            fontFeatures: [FontFeature.tabularFigures()]),
                        onChanged: (_) => setLocal(() {}),
                        onSubmitted: (v) {
                          final parsed = int.tryParse(v.trim());
                          if (parsed != null) Navigator.pop(context, parsed);
                        },
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.fill,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 13),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(
                                color: AppColors.blue.withOpacity(0.55),
                                width: 1.2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(children: [
                        ghostBtn(Icons.copy_rounded, '复制', () {
                          Clipboard.setData(
                              ClipboardData(text: controller.text.trim()));
                          showTopToast(context, '种子已复制');
                        }),
                        const SizedBox(width: 8),
                        ghostBtn(Icons.casino_rounded, '随机', () {
                          controller.text = '${_random.nextInt(4294967295)}';
                          controller.selection = TextSelection(
                              baseOffset: 0,
                              extentOffset: controller.text.length);
                          HapticFeedback.selectionClick();
                          setLocal(() {});
                        }),
                        const Spacer(),
                        Pressable(
                          onTap: valid
                              ? () => Navigator.pop(
                                  context, int.parse(controller.text.trim()))
                              : null,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            height: 38,
                            padding: const EdgeInsets.symmetric(horizontal: 22),
                            decoration: BoxDecoration(
                              color: valid
                                  ? AppColors.blue
                                  : AppColors.ink3.withOpacity(0.45),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            alignment: Alignment.center,
                            child: const Text('确定',
                                style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white)),
                          ),
                        ),
                      ]),
                    ]),
                  );
                }),
              ),
            ),
          ),
        ),
      ),
    );
    if (result != null) {
      setState(() => _seed = result);
      _saveIndex();
    }
  }

  Future<void> _addAccountDialog() async {
    final nameC = TextEditingController();
    final tokenC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('添加 NovelAI 账号'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: nameC,
            decoration: const InputDecoration(labelText: '账号名称（如 主账号/备用）'),
          ),
          TextField(
            controller: tokenC,
            obscureText: true,
            decoration: const InputDecoration(
                labelText: 'Persistent API Token', hintText: '只存本机安全存储，界面掩码显示'),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBlue),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('添加并切换'),
          ),
        ],
      ),
    );
    if (ok == true) {
      if (tokenC.text.trim().isEmpty) {
        _toast('Token 不能为空');
        return;
      }
      await AccountManager.instance.add(
          nameC.text.trim().isEmpty ? '账号' : nameC.text.trim(),
          tokenC.text.trim());
      setState(() => _sub = null);
      _refreshSub();
      _toast('已切换到新账号');
    }
  }

  void _openAccount() {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭账户',
      barrierColor: AppColors.ink.withOpacity(0.14),
      transitionDuration: const Duration(milliseconds: 360),
      transitionBuilder: (context, anim, secondary, child) {
        final curved =
            CurvedAnimation(parent: anim, curve: AppMotion.fluidSpring);
        return FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: AppMotion.ease),
          child: SlideTransition(
            position:
                Tween<Offset>(begin: const Offset(0, -0.035), end: Offset.zero)
                    .animate(curved),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.94, end: 1).animate(curved),
              alignment: Alignment.topRight,
              child: child,
            ),
          ),
        );
      },
      pageBuilder: (sheetContext, anim, secondary) => StatefulBuilder(
        builder: (context, setSheet) => ValueListenableBuilder<int>(
          valueListenable: AccountStatusStore.instance.revision,
          builder: (context, _, __) {
            final sub = _sub;
            final active = AccountManager.instance.active;
            final media = MediaQuery.of(context);
            return Material(
              type: MaterialType.transparency,
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding:
                      EdgeInsets.fromLTRB(12, media.padding.top + 60, 12, 12),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 372,
                      maxHeight: media.size.height - media.padding.top - 178,
                    ),
                    child: Frosted(
                      blur: 6,
                      color: const Color(0xF2FFFFFF),
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(color: const Color(0xA6FFFFFF)),
                      shadows: const [
                        BoxShadow(
                            color: Color(0x2E000000),
                            blurRadius: 36,
                            offset: Offset(0, 16)),
                      ],
                      // 标题区固定，内容区独立滚动，滚动时顶部不被切
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
                          child: Row(children: [
                            const MascotAvatar(size: 52),
                            const SizedBox(width: 12),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text(
                                      active == null
                                          ? '未登录'
                                          : '${active.name} · ${sub?.tierName ?? ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 19,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -0.38)),
                                  Text(
                                      active == null
                                          ? '在设置里录入 Token'
                                          : 'Token ${active.masked} · ${sub != null && sub.active ? '订阅有效' : '订阅状态未知'}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          color: Color(0xFF5F5F66),
                                          fontSize: 11.5,
                                          height: 1.45)),
                                ])),
                            const SizedBox(width: 8),
                            IconButton(
                                style: IconButton.styleFrom(
                                    backgroundColor: AppColors.fill,
                                    fixedSize: const Size(34, 34),
                                    minimumSize: const Size(34, 34),
                                    padding: EdgeInsets.zero),
                                onPressed: () => _refreshAllSubs(),
                                icon: const Icon(Icons.refresh,
                                    size: 17, color: kGray)),
                          ]),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (AccountManager
                                      .instance.accounts.isNotEmpty) ...[
                                    const SizedBox(height: 14),
                                    AccountSwitcher(
                                      accounts:
                                          AccountManager.instance.accounts,
                                      activeId:
                                          AccountManager.instance.activeId,
                                      onSwitch: (id) async {
                                        await AccountManager.instance
                                            .switchTo(id);
                                        setState(() {
                                          _sub = null;
                                          _subError = null;
                                        });
                                        _refreshAllSubs();
                                      },
                                      onAdd: () async {
                                        Navigator.pop(sheetContext);
                                        await _addAccountDialog();
                                      },
                                      onDelete: (account) async {
                                        await AccountManager.instance
                                            .remove(account.id);
                                        setState(() {
                                          _sub = null;
                                          _subError = null;
                                        });
                                        _refreshAllSubs();
                                        _toast('已删除账号「${account.name}」');
                                      },
                                    ),
                                  ] else ...[
                                    const SizedBox(height: 12),
                                    SizedBox(
                                      width: double.infinity,
                                      child: FilledButton(
                                        style: FilledButton.styleFrom(
                                            backgroundColor: kBlue),
                                        onPressed: () async {
                                          Navigator.pop(sheetContext);
                                          await _addAccountDialog();
                                        },
                                        child: const Text('添加账号'),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 16),
                                  if (active != null && sub == null) ...[
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 16, vertical: 14),
                                      decoration: BoxDecoration(
                                        color: _subError != null
                                            ? AppColors.red.withOpacity(0.07)
                                            : const Color(0xA8FFFFFF),
                                        borderRadius: BorderRadius.circular(20),
                                        border: Border.all(
                                            color: _subError != null
                                                ? AppColors.red
                                                    .withOpacity(0.25)
                                                : const Color(0xBFFFFFFF)),
                                      ),
                                      child: _loadingSub
                                          ? const Row(children: [
                                              SizedBox(
                                                  width: 16,
                                                  height: 16,
                                                  child:
                                                      CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                          color: kBlue)),
                                              SizedBox(width: 10),
                                              Text('正在查询账户状态…',
                                                  style: TextStyle(
                                                      fontSize: 13.5)),
                                            ])
                                          : Row(children: [
                                              const Icon(Icons.error_outline,
                                                  size: 18,
                                                  color: AppColors.red),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                  child: Text(
                                                      _subError ?? '账户状态尚未查询',
                                                      style: const TextStyle(
                                                          fontSize: 13,
                                                          height: 1.4))),
                                              TextButton(
                                                onPressed: () =>
                                                    _refreshAllSubs(),
                                                child: const Text('重试'),
                                              ),
                                            ]),
                                    ),
                                    const SizedBox(height: 14),
                                  ],
                                  if (sub != null) ...[
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 16, vertical: 14),
                                      decoration: BoxDecoration(
                                        color: const Color(0xA8FFFFFF),
                                        borderRadius: BorderRadius.circular(20),
                                        border: Border.all(
                                            color: const Color(0xBFFFFFFF)),
                                        boxShadow: const [
                                          BoxShadow(
                                              color: Color(0x0D000000),
                                              blurRadius: 14,
                                              offset: Offset(0, 2))
                                        ],
                                      ),
                                      child: Row(children: [
                                        const Icon(Icons.auto_awesome,
                                            size: 22, color: kBlue),
                                        const SizedBox(width: 12),
                                        Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text('${sub.anlas}',
                                                  style: const TextStyle(
                                                      fontSize: 30,
                                                      height: 1.1,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      letterSpacing: -0.9,
                                                      fontFeatures: [
                                                        FontFeature
                                                            .tabularFigures()
                                                      ])),
                                              const Text('Anlas 余额',
                                                  style: TextStyle(
                                                      fontSize: 11.5,
                                                      color: kGray)),
                                            ]),
                                      ]),
                                    ),
                                    const SizedBox(height: 14),
                                    _quotaBar('V5 常规额度（剩余）', sub.usagePercent),
                                    const SizedBox(height: 10),
                                    _quotaBar('V5 额外额度', sub.purchasedPercent),
                                    const SizedBox(height: 10),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: Builder(builder: (context) {
                                        final (quotaImgs, anlasImgs) =
                                            _estimateImages(sub);
                                        final total = quotaImgs + anlasImgs;
                                        final refNote = _activeRefCount > 0
                                            ? ' · 精确参考 ×$_activeRefCount'
                                            : '';
                                        return Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              sub.timeUntilNextPercent > 0
                                                  ? '恢复约 ${(86400 / sub.timeUntilNextPercent).toStringAsFixed(1)}%/天 · 下个 1% 约 ${sub.timeUntilNextPercent ~/ 3600} 小时 ${(sub.timeUntilNextPercent % 3600) ~/ 60} 分'
                                                  : '额度恢复信息暂不可用',
                                              style: const TextStyle(
                                                  color: kGray,
                                                  fontSize: 11.5,
                                                  height: 1.55),
                                            ),
                                            Text(
                                              '${_quotaFullText(sub)} · 额外额度不自动恢复',
                                              style: const TextStyle(
                                                  color: kGray,
                                                  fontSize: 11.5,
                                                  height: 1.55),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              '按当前设置约可生成 $total 张',
                                              style: const TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppColors.ink),
                                            ),
                                            Text(
                                              '额度内 $quotaImgs 张 + Anlas 约 $anlasImgs 张（${_model.label} · $_width×$_height · $_steps 步$refNote）',
                                              style: const TextStyle(
                                                  color: kGray,
                                                  fontSize: 11.5,
                                                  height: 1.55),
                                            ),
                                            const Text(
                                              '估算口径：额度每张约 −0.06% 起随尺寸/步数缩放，精确参考 5 Anlas/张，超额度约 18 Anlas/张，实际以官方结算为准',
                                              style: TextStyle(
                                                  color: kGray,
                                                  fontSize: 10.5,
                                                  height: 1.5),
                                            ),
                                          ],
                                        );
                                      }),
                                    ),
                                    if (_subUpdatedAt != null) ...[
                                      const SizedBox(height: 4),
                                      Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          '上次查询 ${_subUpdatedAt!.hour.toString().padLeft(2, '0')}:${_subUpdatedAt!.minute.toString().padLeft(2, '0')}:${_subUpdatedAt!.second.toString().padLeft(2, '0')}${_loadingSub ? ' · 刷新中…' : ''}',
                                          style: const TextStyle(
                                              color: kGray, fontSize: 11),
                                        ),
                                      ),
                                    ],
                                  ],
                                  const SizedBox(height: 8),
                                  Row(children: [
                                    Text(
                                        '今日已生成 ${_records.where((e) {
                                          final d = DateTime
                                              .fromMillisecondsSinceEpoch(
                                                  e.createdAt);
                                          final n = DateTime.now();
                                          return d.year == n.year &&
                                              d.month == n.month &&
                                              d.day == n.day;
                                        }).length} 张',
                                        style: const TextStyle(
                                            color: kGray, fontSize: 13)),
                                    const Spacer(),
                                    TextButton(
                                      onPressed: () {
                                        Navigator.pop(sheetContext);
                                        Navigator.push(
                                          this.context,
                                          MaterialPageRoute(
                                            builder: (context) => StatsPage(
                                              records: _records,
                                              favoriteCount: _images
                                                  .where((e) => e.favorite)
                                                  .length,
                                              imageCount: _images.length,
                                            ),
                                          ),
                                        );
                                      },
                                      child: const Text('历史统计 ›'),
                                    ),
                                  ]),
                                ]),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _quotaBar(String label, double percent) {
    return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Row(children: [
        Text(label,
            style: const TextStyle(
                fontSize: 13.5, fontWeight: FontWeight.w600, color: kInk)),
        const Spacer(),
        Text('${percent.toStringAsFixed(1)}%',
            style: const TextStyle(
                fontSize: 15,
                color: kBlue,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                fontFeatures: [FontFeature.tabularFigures()])),
      ]),
      const SizedBox(height: 9),
      LinearProgressIndicator(
        value: (percent / 100).clamp(0, 1),
        minHeight: 8,
        backgroundColor: const Color(0x29787880),
        color: kBlue,
        borderRadius: BorderRadius.circular(99),
      ),
    ]);
  }

  Future<void> _openSettings() async {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭设置',
      barrierColor: AppColors.ink.withOpacity(0.14),
      transitionDuration: const Duration(milliseconds: 380),
      transitionBuilder: (context, anim, secondary, child) {
        final curved = CurvedAnimation(
            parent: anim, curve: const Cubic(0.32, 1.18, 0.36, 1));
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.92, end: 1).animate(curved),
            alignment: Alignment.topRight,
            child: child,
          ),
        );
      },
      pageBuilder: (context, anim, secondary) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 60, 12, 12),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.97),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: Colors.white.withOpacity(0.62)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.06),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                  BoxShadow(
                    color: Colors.black.withOpacity(0.16),
                    blurRadius: 36,
                    offset: const Offset(0, 16),
                  ),
                ],
              ),
              child: SettingsPage(
                onAccountsChanged: () {
                  setState(() {
                    _sub = null;
                    _subError = null;
                  });
                  _refreshAllSubs();
                },
                onSettingsChanged: () {
                  setState(() {
                    _width = _settings.defaultWidth;
                    _height = _settings.defaultHeight;
                    _steps = _settings.defaultSteps;
                  });
                  _ambientPath = null;
                  _updateAmbient();
                },
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  void _openPresets() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => PresetsPage(
          currentPrompt: _prompt.text,
          currentUc: _uc.text,
          currentChar: _charPrompt.text,
          currentParams: {
            'model': _model.id,
            'width': _width,
            'height': _height,
            'steps': _steps,
            'cfg': _cfg,
            'sampler': _sampler,
            'quality': _quality,
          },
          codexEntries: CodexManager.instance.entries,
          onApply: (preset) {
            setState(() {
              _applyExternalPrompt(preset.prompt);
              _uc.text = preset.uc;
              _charPrompt.text = preset.charPrompt;
              if (preset.width != null) _width = preset.width!;
              if (preset.height != null) _height = preset.height!;
              if (preset.steps != null) _steps = preset.steps!;
              if (preset.cfg != null) _cfg = preset.cfg!;
              if (preset.sampler != null) _sampler = preset.sampler!;
              if (preset.quality != null) _quality = preset.quality!;
              if (preset.model != null) {
                _model = kModels.firstWhere((m) => m.id == preset.model,
                    orElse: () => _model);
              }
            });
            _persistParams();
            _saveIndex();
            _toast('已应用预设「${preset.name}」');
          },
        ),
      ),
    );
  }

  void _syncSlotHighlight() {
    _prompt.slotStart = _slotStart;
    _prompt.slotEnd = _slotEnd;
    _prompt.showSlot = _slotText.isNotEmpty; // 已设替换位标记常驻，开关只控框选入口
  }

  void _syncFixedHighlight() {
    _relocateFixed();
    _prompt.fixedSegs =
        _fixedSegs.map((e) => (start: e.start, end: e.end)).toList();
  }

  /// 固定段按内容重新定位（唯一匹配）；找不到的保留文本待填入时恢复。
  void _relocateFixed() {
    _fixedSegs = _fixedSegs.map((e) {
      if (e.start >= 0 &&
          e.end <= _prompt.text.length &&
          _prompt.text.substring(e.start, e.end) == e.text) return e;
      final idx = _prompt.text.indexOf(e.text);
      if (idx >= 0) return (start: idx, end: idx + e.text.length, text: e.text);
      return (start: -1, end: -1, text: e.text);
    }).toList();
  }

  /// 外部填入（图库一键/预设）：固定段保留在最前，只替换非固定部分。
  String _mergeFixed(String incoming) {
    // 关闭框选模式后固定段仍生效，只有取消固定才解除
    if (_fixedSegs.isEmpty) return incoming;
    var rest = incoming;
    for (final e in _fixedSegs) {
      rest = rest.replaceAll(e.text, '');
    }
    rest = rest
        .replaceAll(RegExp(r'^[,\s]+'), '')
        .replaceAll(RegExp(r',\s*,'), ',');
    final fixed = _fixedSegs.map((e) => e.text).join(', ');
    final merged = rest.trim().isEmpty ? fixed : '$fixed, ${rest.trim()}';
    // 更新固定段区间
    var pos = 0;
    _fixedSegs = _fixedSegs.map((e) {
      final r = (start: pos, end: pos + e.text.length, text: e.text);
      pos += e.text.length + 2;
      return r;
    }).toList();
    return merged;
  }

  void _applyExternalPrompt(String incoming) {
    _prompt.text = _mergeFixed(incoming);
    _syncFixedHighlight();
    _relocateSlot();
    _syncSlotHighlight();
  }

  bool get _slotValid =>
      _slotStart >= 0 &&
      _slotEnd > _slotStart &&
      _slotEnd <= _prompt.text.length &&
      _prompt.text.substring(_slotStart, _slotEnd) == _slotText;

  /// 文本大改后尝试按内容重新定位替换位；找不到则失效。
  bool _relocateSlot() {
    if (_slotValid) return true;
    if (_slotText.isEmpty) return false;
    final idx = _prompt.text.indexOf(_slotText);
    if (idx >= 0 && _prompt.text.indexOf(_slotText, idx + 1) < 0) {
      _slotStart = idx;
      _slotEnd = idx + _slotText.length;
      _syncSlotHighlight();
      return true;
    }
    return false;
  }

  void _setSlot(int start, int end) {
    _slotStart = start;
    _slotEnd = end;
    _slotText = _prompt.text.substring(start, end);
    _syncSlotHighlight();
    _saveIndex();
  }

  void _clearSlot() {
    _slotStart = -1;
    _slotEnd = -1;
    _slotText = '';
    _syncSlotHighlight();
    _saveIndex();
  }

  /// 小开关胶囊（与生成分辨率小胶囊同款尺寸）
  Widget _modeCapsule({
    required IconData icon,
    required String label,
    required bool on,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        height: 24,
        padding: const EdgeInsets.fromLTRB(8, 0, 9, 0),
        decoration: BoxDecoration(
          color: on ? color.withOpacity(0.14) : AppColors.fill,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
              color: on ? color.withOpacity(0.45) : Colors.transparent,
              width: 0.5),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12.5, color: on ? color : AppColors.ink3),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: on ? color : AppColors.ink2)),
          const SizedBox(width: 4),
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              color: on ? color : AppColors.ink3.withOpacity(0.4),
              shape: BoxShape.circle,
            ),
          ),
        ]),
      ),
    );
  }

  void _addFixed(int start, int end) {
    final text = _prompt.text.substring(start, end).trim();
    if (text.isEmpty) return;
    final idx = _prompt.text.indexOf(text, start);
    _fixedSegs.removeWhere((e) => e.text == text);
    _fixedSegs.add((start: idx, end: idx + text.length, text: text));
    _fixedSegs.sort((a, b) => a.start.compareTo(b.start));
    _syncFixedHighlight();
    _saveIndex();
  }

  void _removeFixedOverlapping(int start, int end) {
    _fixedSegs.removeWhere((e) => start < e.end && end > e.start);
    _syncFixedHighlight();
    _saveIndex();
    _toast('已取消固定');
  }

  /// 拖动固定段重排：文本中同步移动该段到目标固定段位置。
  void _moveFixed(int from, int to) {
    if (from == to || from < 0 || to < 0) return;
    _relocateFixed();
    final seg = _fixedSegs[from];
    final target = _fixedSegs[to];
    if (seg.start < 0 || target.start < 0) return;
    var text = _prompt.text;
    // 先摘除被拖段（含其后逗号分隔）
    var removeEnd = seg.end;
    final tail = text.substring(removeEnd);
    final sep = RegExp(r'^,\s*').firstMatch(tail);
    if (sep != null) removeEnd += sep.end;
    text = text.substring(0, seg.start) + text.substring(removeEnd);
    // 重新定位目标段并插入其前/后
    final tIdx = text.indexOf(target.text);
    if (tIdx < 0) return;
    final insertAt = from < to ? tIdx + target.text.length : tIdx;
    final insert = from < to ? ', ${seg.text}' : '${seg.text}, ';
    text = text.substring(0, insertAt) + insert + text.substring(insertAt);
    _prompt.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: insertAt));
    final moved = _fixedSegs.removeAt(from);
    _fixedSegs.insert(to, moved);
    _relocateFixed();
    _syncFixedHighlight();
    _relocateSlot();
    _syncSlotHighlight();
    _saveIndex();
  }

  Future<void> _editFixed(int i, StateSetter setSheet) async {
    final seg = _fixedSegs[i];
    final ctrl = TextEditingController(text: seg.text)
      ..selection = TextSelection(baseOffset: 0, extentOffset: seg.text.length);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 36),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const Icon(Icons.push_pin_rounded,
                  size: 16, color: Color(0xFFD64F8C)),
              const SizedBox(width: 5),
              const Text('固定标签',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const Spacer(),
              GestureDetector(
                onTap: () => Navigator.pop(ctx),
                child: Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                      color: AppColors.fill, shape: BoxShape.circle),
                  child: const Icon(Icons.close, size: 15, color: kGray),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              style: const TextStyle(fontSize: 13, height: 1.5),
              decoration: InputDecoration(
                hintText: '固定段内容',
                filled: true,
                fillColor: AppColors.fill,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide:
                        const BorderSide(color: Color(0xFFD64F8C), width: 1)),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
            ),
            const SizedBox(height: 6),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('图库填入/预设不会覆盖固定段；关闭框选模式仍生效',
                  style: TextStyle(fontSize: 11, color: kGray)),
            ),
            const SizedBox(height: 14),
            Row(children: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, '__unfix__'),
                style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFD64F8C),
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
                child: const Text('取消固定'),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                style: TextButton.styleFrom(foregroundColor: kGray),
                child: const Text('取消'),
              ),
              const SizedBox(width: 5),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
                style: FilledButton.styleFrom(
                  backgroundColor: kBlue,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(99)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
                ),
                child: const Text('保存'),
              ),
            ]),
          ]),
        ),
      ),
    );
    if (result == null) return;
    setSheet(() {
      if (result == '__unfix__') {
        _fixedSegs.removeAt(i);
      } else if (result.isNotEmpty && result != seg.text) {
        _relocateFixed();
        final cur = _fixedSegs[i];
        if (cur.start >= 0) {
          _prompt.text = _prompt.text.substring(0, cur.start) +
              result +
              _prompt.text.substring(cur.end);
        }
        _fixedSegs[i] =
            (start: cur.start, end: cur.start + result.length, text: result);
      }
      _syncFixedHighlight();
      _relocateSlot();
      _syncSlotHighlight();
    });
    _saveIndex();
  }

  /// 把画师填入替换位：保留权重外壳（如 1.2::artist:x:: 只换名字段）；
  /// 无替换位则插入提示词开头并自动设为替换位。
  Future<void> _applyArtist(String artist) async {
    final tested = _testedCountOf(artist);
    if (tested > 0 && artist != _lastTestedArtist && mounted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('这个画师测过啦'),
          content: Text(
              '$artist 已生成过 $tested 次，重复测试会消耗额度。\n还要填入替换位再测吗？'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('仍要再测')),
          ],
        ),
      );
      if (go != true) return;
    }
    final tag = 'artist:$artist';
    if (!_relocateSlot()) {
      if (_slotText.isNotEmpty) {
        _toast('替换位已失效（提示词改动过大），已插入开头并重设替换位');
      } else {
        _toast('未设置替换位，已插入开头；长按框选可改位置');
      }
      final insert = '$tag, ';
      _prompt.value = TextEditingValue(
        text: '$insert${_prompt.text}',
        selection: TextSelection.collapsed(offset: insert.length),
      );
      _setSlot(0, tag.length);
    } else {
      final m = RegExp(r'^(-?\d+(?:\.\d+)?::)([\s\S]*?)(::)$')
          .firstMatch(_slotText.trim());
      final replacement = m != null ? '${m.group(1)}$tag${m.group(3)}' : tag;
      final newText = _prompt.text.substring(0, _slotStart) +
          replacement +
          _prompt.text.substring(_slotEnd);
      _prompt.value = TextEditingValue(
        text: newText,
        selection:
            TextSelection.collapsed(offset: _slotStart + replacement.length),
      );
      _setSlot(_slotStart, _slotStart + replacement.length);
      _toast('已填入画师 $artist（只替换标记段）');
    }
    _lastTestedArtist = artist;
    if (mounted) setState(() {});
    _saveIndex();
  }

  void _showTestedArtists(BuildContext ctx) {
    final tested = _testedArtists();
    // 显示名优先取持久记录原名，其次托盘名，最后 normalized 名
    final names = <String, String>{
      for (final e in TestedArtistStore.instance.records.value.entries)
        e.key: (e.value['name'] ?? e.key).toString(),
      for (final it in ArtistTrayStore.instance.items.value)
        TestedArtistStore.normalize(it.name): it.name,
    };
    final rows = tested.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    showModalBottomSheet<void>(
      context: ctx,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (sheetCtx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.7),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
              child: Row(children: [
                const Text('已测画师',
                    style: TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w700, color: kInk)),
                const SizedBox(width: 8),
                Text('${rows.length} 位 · 生成历史自动检测',
                    style: const TextStyle(fontSize: 12, color: kGray)),
                const Spacer(),
                IconButton(
                    onPressed: () => Navigator.pop(sheetCtx),
                    icon: const Icon(Icons.close, color: kGray)),
              ]),
            ),
            if (rows.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 18, 24, 30),
                child: Text('还没有生成过的画师',
                    style: TextStyle(fontSize: 13, color: kGray)),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                  itemCount: rows.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(children: [
                      const Icon(Icons.check_circle_outline,
                          size: 16, color: kBlue),
                      const SizedBox(width: 9),
                      Expanded(
                          child: Text(names[rows[i].key] ?? rows[i].key,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13.5, color: kInk))),
                      Text('已测 ×${rows[i].value}',
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFFB25E00))),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  void _openArtistTray() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final items = ArtistTrayStore.instance.items.value;
          return Container(
            constraints:
                BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.72),
            margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            decoration: BoxDecoration(
              color: const Color(0xF7FFFFFF),
              borderRadius: BorderRadius.circular(28),
              boxShadow: AppShadow.sheet,
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
                child: Row(children: [
                  const Text('画师托盘',
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: kInk)),
                  const SizedBox(width: 8),
                  Text('${items.length} 位',
                      style: const TextStyle(fontSize: 12, color: kGray)),
                  const Spacer(),
                  TextButton(
                    onPressed: () => _showTestedArtists(ctx),
                    child: Text('已测 ${_testedArtists().length} 位',
                        style: const TextStyle(fontSize: 12)),
                  ),
                  if (items.isNotEmpty)
                    TextButton(
                      onPressed: () async {
                        await ArtistTrayStore.instance.clear();
                        setSheet(() {});
                      },
                      child: const Text('清空'),
                    ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close, color: kGray),
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Row(children: [
                  Expanded(
                    child: Text(
                        _slotValid || _slotText.isNotEmpty
                            ? '点选填入替换位「$_slotText」，其余提示词不动'
                            : '未设置替换位：点选将插入开头并设为替换位',
                        style: const TextStyle(fontSize: 12, color: kGray)),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      setState(() => _seedLocked = true);
                      _saveIndex();
                      setSheet(() {});
                      _toast('种子已锁定 $_seed，逐个切换同种子对比');
                    },
                    icon: Icon(
                        _seedLocked ? Icons.lock : Icons.lock_open_outlined,
                        size: 15),
                    label: Text(_seedLocked ? '种子已锁定' : '锁定种子对比',
                        style: const TextStyle(fontSize: 12)),
                  ),
                ]),
              ),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(24, 18, 24, 30),
                  child: Text('托盘是空的\n在灵感图库详情或长按卡片，把感兴趣的画师加进来，攒几个再逐个测',
                      textAlign: TextAlign.center,
                      style:
                          TextStyle(fontSize: 13, color: kGray, height: 1.6)),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(14, 2, 14, 16),
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final it = items[i];
                      final active = it.name == _lastTestedArtist;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: GestureDetector(
                          onTap: () {
                            Navigator.pop(ctx);
                            _applyArtist(it.name);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: active
                                  ? kBlue.withOpacity(0.08)
                                  : AppColors.fill,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                  color: active
                                      ? kBlue.withOpacity(0.35)
                                      : Colors.transparent),
                            ),
                            child: Row(children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: it.previewUrl.isEmpty
                                    ? Container(
                                        width: 46,
                                        height: 46,
                                        color: AppColors.fillSolid,
                                        child: const Icon(
                                            Icons.palette_outlined,
                                            color: kGray))
                                    : Image.network(it.previewUrl,
                                        width: 46,
                                        height: 46,
                                        fit: BoxFit.cover,
                                        cacheWidth: 140,
                                        headers: booruImageHeaders(it.source),
                                        errorBuilder: (_, __, ___) => Container(
                                            width: 46,
                                            height: 46,
                                            color: AppColors.fillSolid,
                                            child: const Icon(
                                                Icons.broken_image_outlined,
                                                color: kGray))),
                              ),
                              const SizedBox(width: 11),
                              Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(it.name,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: kInk)),
                                      Text(
                                          '${it.source == 'danbooru' ? 'Danbooru' : 'Gelbooru'}${it.postId > 0 ? ' · #${it.postId}' : ''}${active ? ' · 当前测试中' : ''}${_testedCountOf(it.name) > 0 ? ' · 已测 ×${_testedCountOf(it.name)}' : ''}',
                                          style: TextStyle(
                                              fontSize: 11.5,
                                              color: _testedCountOf(it.name) > 0
                                                  ? const Color(0xFFB25E00)
                                                  : kGray)),
                                    ]),
                              ),
                              IconButton(
                                tooltip: '移除',
                                onPressed: () async {
                                  await ArtistTrayStore.instance
                                      .remove(it.name);
                                  setSheet(() {});
                                },
                                icon: const Icon(Icons.close,
                                    size: 17, color: kGray),
                              ),
                            ]),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ]),
          );
        },
      ),
    );
  }

  void _openExplore() {
    // 保活：首次建页后常驻，之后只显隐，列表/滚动/详情位置全保留不重载
    _explorePageCache ??= ExplorePage(
      testedArtists: _testedArtists(),
      onClose: () => setState(() => _exploreVisible = false),
      onTestArtist: (artist, session) {
        setState(() => _exploreVisible = false);
        _applyArtist(artist);
      },
      onUsePrompt: (prompt, session) {
        setState(() {
          _exploreVisible = false;
          _applyExternalPrompt(prompt);
        });
        _saveIndex();
        _toast('提示词已填入，打开提示词页确认');
        _openPromptSheet();
      },
      onSendImg2Img: (bytes, name) async {
        final path = await _saveRefBytes(bytes, name);
        setState(() {
          _exploreVisible = false;
          _img2img = Img2ImgConfig(path: path);
        });
        _toast('已设为图生图参考');
        _openImg2ImgPanel();
      },
      onSendPrecise: (bytes, name) async {
        final path = await _saveRefBytes(bytes, name);
        setState(() {
          _exploreVisible = false;
          _preciseRefs.add(PreciseRef(path: path));
        });
        _toast('已加入精确参考');
        _openPrecisePanel();
      },
    );
    setState(() => _exploreVisible = true);
  }

  /// 从相册导入图片入库；PNG 若带 NovelAI 元数据（tEXt/iTXt Comment JSON）
  /// 一并解析提示词/种子/参数。返回是否导入成功。
  Future<bool> _importToGallery() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return false;
    try {
      final bytes = await picked.readAsBytes();
      final dir = Directory('${_docsDir!.path}/images');
      await dir.create(recursive: true);
      final ext = picked.path.contains('.')
          ? picked.path.split('.').last.toLowerCase()
          : 'png';
      final file = File(
          '${dir.path}/import_${DateTime.now().millisecondsSinceEpoch}.$ext');
      await file.writeAsBytes(bytes);
      var width = 832, height = 1216;
      try {
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        width = frame.image.width;
        height = frame.image.height;
        frame.image.dispose();
        codec.dispose();
      } catch (_) {}
      final meta = _parseNovelAiMetadata(bytes);
      final img = GenImage(
        path: file.path,
        prompt: (meta['prompt'] ?? '') as String,
        uc: (meta['uc'] ?? '') as String,
        charPrompt: '',
        seed: (meta['seed'] as num?)?.toInt() ?? 0,
        model: (meta['model'] ?? '') as String,
        width: (meta['width'] as num?)?.toInt() ?? width,
        height: (meta['height'] as num?)?.toInt() ?? height,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        kind: '导入',
        steps: (meta['steps'] as num?)?.toInt() ?? 23,
        cfg: (meta['scale'] as num?)?.toDouble() ?? 5,
      );
      setState(() {
        _images.add(img);
        _current = _images.length - 1;
      });
      await _saveIndex();
      _toast(meta.isEmpty ? '已导入图片（无元数据）' : '已导入并解析 NovelAI 元数据');
      return true;
    } catch (e) {
      _toast('导入失败：$e');
      return false;
    }
  }

  /// 解析 PNG tEXt/iTXt 文本块中的 NovelAI Comment JSON。
  Map<String, dynamic> _parseNovelAiMetadata(Uint8List bytes) {
    try {
      if (bytes.length < 8 ||
          bytes[0] != 0x89 ||
          bytes[1] != 0x50 ||
          bytes[2] != 0x4E ||
          bytes[3] != 0x47) {
        return {};
      }
      var offset = 8;
      String? comment;
      while (offset + 12 <= bytes.length) {
        final len = (bytes[offset] << 24) |
            (bytes[offset + 1] << 16) |
            (bytes[offset + 2] << 8) |
            bytes[offset + 3];
        final type =
            String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
        final dataStart = offset + 8;
        final dataEnd = dataStart + len;
        if (dataEnd > bytes.length) break;
        if (type == 'tEXt' || type == 'iTXt') {
          final data = bytes.sublist(dataStart, dataEnd);
          final zero = data.indexOf(0);
          if (zero > 0) {
            final keyword = String.fromCharCodes(data.sublist(0, zero));
            String text;
            if (type == 'tEXt') {
              text = utf8.decode(data.sublist(zero + 1), allowMalformed: true);
            } else {
              // iTXt: keyword\0 compFlag compMethod lang\0 translated\0 text
              var pos = zero + 3;
              while (pos < data.length && data[pos] != 0) pos++;
              pos++;
              while (pos < data.length && data[pos] != 0) pos++;
              pos++;
              text = pos < data.length
                  ? utf8.decode(data.sublist(pos), allowMalformed: true)
                  : '';
            }
            if (keyword == 'Comment' || keyword == 'Description') {
              comment = text;
            }
          }
        }
        if (type == 'IEND') break;
        offset = dataEnd + 4; // 跳过 CRC
      }
      if (comment == null) return {};
      final decoded = jsonDecode(comment);
      if (decoded is! Map<String, dynamic>) return {};
      // Source 字段形如 NovelAI Diffusion V5 Full ...，映射回模型 id
      final source = (decoded['source'] ?? decoded['Source'] ?? '') as String;
      if ((decoded['model'] ?? '') == '' && source.isNotEmpty) {
        decoded['model'] = source.contains('V5 Full')
            ? 'nai-diffusion-5-full'
            : source.contains('V5 Curated')
                ? 'nai-diffusion-5-curated'
                : source.contains('V4.5 Full')
                    ? 'nai-diffusion-4-5-full'
                    : source.contains('V4.5 Curated')
                        ? 'nai-diffusion-4-5-curated'
                        : '';
      }
      return decoded;
    } catch (_) {
      return {};
    }
  }

  void _openGallery() {
    // 保活：首次建页后常驻，之后只显隐，筛选/滚动/多选状态全保留不重载
    _galleryPageCache ??= GalleryPage(
      images: _images,
      artistTestMode: _artistTestMode,
      testedArtistCount: _testedArtists().length,
      onClose: () => setState(() => _galleryVisible = false),
      onImport: _importToGallery,
      onRegenerate: (img) {
        setState(() {
          _galleryVisible = false;
          _prompt.text = img.prompt;
          _uc.text = img.uc;
          _charPrompt.text = img.charPrompt;
          _seed = img.seed;
          _seedLocked = true;
          _width = img.width;
          _height = img.height;
        });
        _persistParams();
        _saveIndex();
        _generate();
      },
      onImg2Img: (img) {
        setState(() {
          _galleryVisible = false;
          _img2img = Img2ImgConfig(path: img.path);
        });
        _openImg2ImgPanel();
      },
      onUpscale: (img) => _openUpscale(img),
      onInpaint: (img) => _openInpaint(img),
      onChanged: () {
        _saveIndex();
        if (mounted) setState(() {});
      },
      onReuse: (img) {
        setState(() {
          _galleryVisible = false;
          _prompt.text = img.prompt;
          _uc.text = img.uc;
          _charPrompt.text = img.charPrompt;
          _seed = img.seed;
          _seedLocked = true;
          _width = img.width;
          _height = img.height;
          final idx = _images.indexOf(img);
          if (idx >= 0) _current = idx;
        });
        _persistParams();
        _saveIndex();
        _toast('已复用提示词并锁定种子');
      },
    );
    setState(() => _galleryVisible = true);
  }

  void _openPromptSheet() {
    var tab = 0; // 0 正面 1 负面 2 角色 3 参数
    int? category; // null 全部
    var floatPos = const Offset(-1, -1); // 悬浮窗位置（-1 表示默认右上）
    var floatHidden = false;
    var floatBig = false;
    var dictSuggestions = <TagItem>[];
    var dictCounts = <int, int>{}; // 词库全量分类计数
    var dictQuery = '';
    var visibleCount = 40; // 补全分页：首屏 40，下滑每页 +40
    var pageKey = '';
    var completionArmed = false; // 打开页面不弹补全，开始输入/修改后才显示
    var completionDismissed = false; // 点×关闭本次补全，继续输入重新出现
    var multiSelect = <String>{}; // 长按多选插入

    HighlightController controllerFor(int t) => t == 0
        ? _prompt
        : t == 1
            ? _uc
            : _charPrompt;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheet) {
            final media = MediaQuery.of(context);
            final keyboard = media.viewInsets.bottom;
            final controller = controllerFor(tab);
            // 自适应抬高：按内容行数估算，封顶 85%
            final lines = '\n'.allMatches(controller.text).length +
                (controller.text.length / 34).ceil();
            var factor = 0.55 + max(0, lines - 4) * 0.018;
            factor = factor.clamp(0.55, 0.85);
            final sheetHeight = media.size.height * factor;

            // 补全：当前段（最后一个逗号之后）
            final text = controller.text;
            final sel = controller.selection;
            final cursor = sel.isValid ? sel.baseOffset : text.length;
            final before = text.substring(0, cursor.clamp(0, text.length));
            final segStart = before.lastIndexOf(',') + 1;
            final rawSegment = before.substring(segStart).trim();
            final shell = parseWeightShell(rawSegment);
            final segment = shell.$1; // 权重外壳内层，补全只查内层
            // 已写标签与上下文（联想/历史/意图用）
            final writtenTags = text
                .split(',')
                .map((e) => parseWeightShell(e.trim()).$1
                    .replaceFirst('artist:', '')
                    .trim()
                    .toLowerCase())
                .where((e) => e.isNotEmpty && e != segment.toLowerCase())
                .toList();
            final writtenSet = writtenTags.toSet();
            // 固定标签/画师测试模式下抑制补全，避免框选时误触发遮挡
            final modeSuppress = _fixedMode || _artistTestMode;
            final showCompletion = _settings.completionEnabled &&
                tab < 3 &&
                !modeSuppress &&
                completionArmed &&
                !completionDismissed &&
                segment.isNotEmpty;
            final liteAll =
                showCompletion ? searchTags(segment, null) : const <TagItem>[];
            // 完整词库异步合并（已下载时，按设置来源查对照表/amenorira/合并）
            final src = _settings.dictSource;
            final wantFfdkj =
                src != 'amenorira' && DictManager.instance.downloaded;
            final wantAme =
                src != 'ffdkj' && AmenoriraManager.instance.downloaded;
            final wantEcdict = EcdictManager.instance.downloaded;
            if (showCompletion &&
                (wantFfdkj || wantAme || wantEcdict) &&
                dictQuery != '$segment|$src') {
              dictQuery = '$segment|$src';
              final queryKey = dictQuery;
              // 全量候选池：主源各取 800（按热度），分类本地过滤+下滑分页，
              // 不再截断 32 条；计数走 COUNT 全量。
              Future.wait<dynamic>([
                if (wantAme)
                  AmenoriraManager.instance.search(segment, null, limit: 800),
                if (wantFfdkj)
                  DictManager.instance.search(segment, null, limit: 800),
                if (wantEcdict)
                  EcdictManager.instance.search(segment, limit: 20),
                if (wantAme && _homophonePinyin(segment) != null)
                  AmenoriraManager.instance
                      .search(_homophonePinyin(segment)!, null, limit: 200),
                if (wantAme && decodeShuangpin(segment) != null)
                  AmenoriraManager.instance
                      .search(decodeShuangpin(segment)!, null, limit: 200),
                if (wantAme)
                  AmenoriraManager.instance.categoryCounts(segment),
                if (!wantAme && wantFfdkj)
                  DictManager.instance.categoryCounts(segment),
              ]).then((results) {
                if (dictQuery != queryKey) return; // 输入已变，丢弃旧结果
                final merged = <String, TagItem>{};
                var counts = <int, int>{};
                for (final r in results) {
                  if (r is List<TagItem>) {
                    for (final t in r) {
                      merged.putIfAbsent(t.en, () => t);
                    }
                  } else if (r is Map<int, int>) {
                    counts = r;
                  }
                }
                dictSuggestions = merged.values.toList();
                dictCounts = counts;
                if (sheetContext.mounted) setSheet(() {});
              }).catchError((Object e) {
                AppLog.instance.warn('补全', '词库查询失败：$e');
              });
            }
            if (!showCompletion) {
              dictQuery = '';
              dictSuggestions = [];
              dictCounts = {};
            }
            final mergedAll = <String, TagItem>{};
            for (final t in liteAll) {
              mergedAll[t.en] = t;
            }
            for (final t in dictSuggestions) {
              mergedAll.putIfAbsent(t.en, () => t);
            }
            if (showCompletion && _settings.codexEnabled) {
              for (final t in CodexManager.instance.searchAsTags(segment)) {
                mergedAll.putIfAbsent('法典:${t.cn}', () => t);
              }
            }
            if (showCompletion) {
              for (final t in associationSuggestions(
                  writtenTags, segment, writtenSet)) {
                mergedAll.putIfAbsent(t.en, () => t);
              }
              for (final t in fuzzyLiteSearch(segment)) {
                mergedAll.putIfAbsent(t.en, () => t);
              }
            }
            // 分类计数：词库全量 COUNT 为准，候选池（含联想/法典）只补大不缩小
            final counts = <int, int>{...dictCounts};
            final poolCounts = <int, int>{};
            for (final t in mergedAll.values) {
              poolCounts[t.category] = (poolCounts[t.category] ?? 0) + 1;
            }
            poolCounts.forEach((k, v) {
              if (v > (counts[k] ?? 0)) counts[k] = v;
            });
            final showCompletionLayer = showCompletion && mergedAll.isNotEmpty;
            final suggestions = showCompletion
                ? rankSuggestions(
                    mergedAll.values
                        .where((t) =>
                            category == null || t.category == category)
                        .toList(),
                    segment,
                    writtenTags,
                    writtenSet)
                : const <TagItem>[];
            // 输入/分类变化时分页重置回首屏
            final curPageKey = '$segment|${category ?? -1}';
            if (curPageKey != pageKey) {
              pageKey = curPageKey;
              visibleCount = 40;
            }
            final visibleSuggestions =
                suggestions.take(visibleCount).toList();

            void insertTag(TagItem t) {
              final base = t.category == 1
                  ? 'artist:${t.en}'
                  : t.en; // 不自动加空格，粘连只检测提示、手动修复
              // 保留权重外壳：1.2::旧:: 换词后仍是 1.2::新::
              final insert = '${shell.$2}$base${shell.$3}';
              final after = text.substring(cursor.clamp(0, text.length));
              final head = before.substring(0, segStart);
              final newText = '$head $insert, $after'.replaceAll('  ', ' ');
              controller.value = TextEditingValue(
                text: newText,
                selection: TextSelection.collapsed(
                    offset: head.length + insert.length + 3),
              );
              CompletionHistory.instance.record(t.en, writtenTags);
              setSheet(() => category = null);
              _saveIndex();
            }

            void insertMulti() {
              if (multiSelect.isEmpty) return;
              final picked = suggestions
                  .where((t) => multiSelect.contains(t.en))
                  .toList();
              final parts = picked
                  .map((t) => t.category == 1 ? 'artist:${t.en}' : t.en)
                  .join(', ');
              final after = text.substring(cursor.clamp(0, text.length));
              final head = before.substring(0, segStart);
              final newText = '$head $parts, $after'.replaceAll('  ', ' ');
              controller.value = TextEditingValue(
                text: newText,
                selection: TextSelection.collapsed(
                    offset: head.length + parts.length + 3),
              );
              for (final t in picked) {
                CompletionHistory.instance.record(t.en, writtenTags);
              }
              setSheet(() => multiSelect = {});
              _saveIndex();
            }

            final img = _currentImage;
            return Padding(
              padding: EdgeInsets.only(bottom: keyboard),
              child: Container(
                height: sheetHeight,
                decoration: const BoxDecoration(
                  color: Color(0xF2FFFFFF),
                  borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
                  boxShadow: AppShadow.sheet,
                ),
                child: Stack(
                  children: [
                    Column(
                      children: [
                        const SizedBox(height: 9),
                        Container(
                          width: 34,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 5, 8, 8),
                          child: Row(children: [
                            Expanded(
                                child: _tabBar(tab, (i) {
                              setSheet(() {
                                tab = i;
                                category = null;
                                completionArmed = false;
                              });
                            })),
                            IconButton(
                              tooltip: '提示词预设',
                              onPressed: _openPresets,
                              icon: const Icon(Icons.bookmark_outline,
                                  color: kBlue),
                            ),
                            if (_settings.promptFloatPreview &&
                                floatHidden &&
                                img != null)
                              IconButton(
                                onPressed: () =>
                                    setSheet(() => floatHidden = false),
                                icon: const Icon(Icons.image_outlined,
                                    color: kBlue),
                              ),
                            IconButton(
                              onPressed: () => Navigator.pop(context),
                              icon: const Icon(Icons.close, color: kGray),
                            ),
                          ]),
                        ),
                        Expanded(
                          child: tab == 3
                              ? _paramsTab(setSheet)
                              : Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14),
                                  child: Stack(children: [
                                    Column(children: [
                                      if (tab == 0) ...[
                                        // 顶部功能下方小开关：固定标签 / 画师测试（生成分辨率小胶囊同款）
                                        Row(children: [
                                          _modeCapsule(
                                            icon: Icons.push_pin_outlined,
                                            label: '固定标签',
                                            on: _fixedMode,
                                            color: const Color(0xFFD64F8C),
                                            onTap: () => setSheet(() {
                                              _fixedMode = !_fixedMode;
                                              completionArmed = false;
                                              _syncFixedHighlight();
                                              _saveIndex();
                                              if (_fixedMode) {
                                                _toast(
                                                    '固定标签框选已开启：长按框选一段设为固定（补全已暂停）');
                                              } else if (_fixedSegs
                                                  .isNotEmpty) {
                                                _toast('框选已关闭，已固定段仍生效');
                                              }
                                            }),
                                          ),
                                          const SizedBox(width: 7),
                                          _modeCapsule(
                                            icon: Icons.palette_outlined,
                                            label: '画师测试',
                                            on: _artistTestMode,
                                            color: const Color(0xFF6B4FA1),
                                            onTap: () => setSheet(() {
                                              _artistTestMode =
                                                  !_artistTestMode;
                                              completionArmed = false;
                                              _syncSlotHighlight();
                                              _saveIndex();
                                              if (_artistTestMode) {
                                                _toast(_slotText.isEmpty
                                                    ? '画师测试已开启：长按框选画师段设替换位 · 已检测到生成过的画师 ${_testedArtists().length} 位，托盘与图库会标记已测'
                                                    : '画师测试已开启：替换位 $_slotText · 已测画师 ${_testedArtists().length} 位会标记避免重复');
                                              } else if (_slotText.isNotEmpty) {
                                                _toast('框选已关闭，替换位仍生效');
                                              }
                                            }),
                                          ),
                                          const Spacer(),
                                          if (_slotText.isNotEmpty)
                                            Flexible(
                                              child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Flexible(
                                                      child: Text(_slotText,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: const TextStyle(
                                                              fontSize: 11,
                                                              color: Color(
                                                                  0xFF6B4FA1))),
                                                    ),
                                                    GestureDetector(
                                                      onTap: () {
                                                        final bak = (
                                                          start: _slotStart,
                                                          end: _slotEnd,
                                                          text: _slotText
                                                        );
                                                        setSheet(_clearSlot);
                                                        _toastUndo('已清除画师替换位',
                                                            () {
                                                          setSheet(() {
                                                            _slotStart =
                                                                bak.start;
                                                            _slotEnd = bak.end;
                                                            _slotText =
                                                                bak.text;
                                                            _syncSlotHighlight();
                                                          });
                                                          _saveIndex();
                                                        });
                                                      },
                                                      child: Container(
                                                        width: 20,
                                                        height: 20,
                                                        margin: const EdgeInsets
                                                            .only(left: 5),
                                                        alignment:
                                                            Alignment.center,
                                                        decoration:
                                                            const BoxDecoration(
                                                          color:
                                                              Color(0x1F6B4FA1),
                                                          shape:
                                                              BoxShape.circle,
                                                        ),
                                                        child: const Icon(
                                                            Icons.close,
                                                            size: 12,
                                                            color: Color(
                                                                0xFF6B4FA1)),
                                                      ),
                                                    ),
                                                  ]),
                                            ),
                                        ]),
                                        // 固定段 chips：拖动重排、点按修改、长按取消固定
                                        if (_fixedSegs.isNotEmpty) ...[
                                          const SizedBox(height: 7),
                                          SizedBox(
                                            height: 26,
                                            child: ListView.separated(
                                              scrollDirection: Axis.horizontal,
                                              itemCount: _fixedSegs.length,
                                              separatorBuilder: (_, __) =>
                                                  const SizedBox(width: 5),
                                              itemBuilder: (_, i) {
                                                final seg = _fixedSegs[i];
                                                final chip = Container(
                                                  padding:
                                                      const EdgeInsets.fromLTRB(
                                                          9, 0, 4, 0),
                                                  alignment: Alignment.center,
                                                  decoration: BoxDecoration(
                                                    color:
                                                        const Color(0x1FE86BA7),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            99),
                                                    border: Border.all(
                                                        color: const Color(
                                                            0x59E86BA7),
                                                        width: 0.5),
                                                  ),
                                                  child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        const Icon(
                                                            Icons
                                                                .push_pin_rounded,
                                                            size: 11,
                                                            color: Color(
                                                                0xFFD64F8C)),
                                                        const SizedBox(
                                                            width: 4),
                                                        ConstrainedBox(
                                                          constraints:
                                                              const BoxConstraints(
                                                                  maxWidth:
                                                                      150),
                                                          child: Text(seg.text,
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: const TextStyle(
                                                                  fontSize:
                                                                      11.5,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                  color: Color(
                                                                      0xFFB03A70))),
                                                        ),
                                                        const SizedBox(
                                                            width: 5),
                                                        GestureDetector(
                                                          onTap: () {
                                                            final bak = seg;
                                                            final at = i;
                                                            setSheet(() {
                                                              _fixedSegs
                                                                  .removeAt(at);
                                                              _syncFixedHighlight();
                                                            });
                                                            _saveIndex();
                                                            _toastUndo('已取消固定',
                                                                () {
                                                              setSheet(() {
                                                                _fixedSegs.insert(
                                                                    at.clamp(
                                                                        0,
                                                                        _fixedSegs
                                                                            .length),
                                                                    bak);
                                                                _syncFixedHighlight();
                                                              });
                                                              _saveIndex();
                                                            });
                                                          },
                                                          child: Container(
                                                            width: 18,
                                                            height: 18,
                                                            alignment: Alignment
                                                                .center,
                                                            decoration:
                                                                const BoxDecoration(
                                                              color: Color(
                                                                  0x26E86BA7),
                                                              shape: BoxShape
                                                                  .circle,
                                                            ),
                                                            child: const Icon(
                                                                Icons.close,
                                                                size: 11,
                                                                color: Color(
                                                                    0xFFD64F8C)),
                                                          ),
                                                        ),
                                                      ]),
                                                );
                                                return DragTarget<int>(
                                                  onAcceptWithDetails: (d) {
                                                    if (d.data == i) return;
                                                    setSheet(() =>
                                                        _moveFixed(d.data, i));
                                                  },
                                                  builder: (_, cand, __) =>
                                                      LongPressDraggable<int>(
                                                    data: i,
                                                    feedback: Material(
                                                      color: Colors.transparent,
                                                      child: Transform.scale(
                                                          scale: 1.06,
                                                          child: chip),
                                                    ),
                                                    childWhenDragging: Opacity(
                                                        opacity: 0.35,
                                                        child: chip),
                                                    child: GestureDetector(
                                                      onTap: () => _editFixed(
                                                          i, setSheet),
                                                      child: chip,
                                                    ),
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 8),
                                      ],
                                      Expanded(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 13, vertical: 11),
                                          decoration: BoxDecoration(
                                            color: const Color(0xD9F5F5F7),
                                            borderRadius:
                                                BorderRadius.circular(14),
                                          ),
                                          child: TextField(
                                            controller: controller,
                                            maxLines: null,
                                            expands: true,
                                            textAlignVertical:
                                                TextAlignVertical.top,
                                            style: const TextStyle(
                                                fontSize: 12.5,
                                                height: 1.78,
                                                letterSpacing: -0.125,
                                                color: kInk),
                                            decoration: InputDecoration(
                                              border: InputBorder.none,
                                              hintText: tab == 0
                                                  ? '正面提示词（支持中文/拼音补全）'
                                                  : tab == 1
                                                      ? '负面提示词'
                                                      : '角色提示词（自动加 girl 前缀）',
                                              hintStyle: const TextStyle(
                                                  color: kGray, fontSize: 13),
                                            ),
                                            onChanged: (_) => setSheet(() {
                                              completionArmed = true;
                                              completionDismissed = false;
                                            }),
                                            contextMenuBuilder:
                                                (ctx, editableState) {
                                              final sel = controller.selection;
                                              final hasSel = tab == 0 &&
                                                  sel.isValid &&
                                                  !sel.isCollapsed;
                                              final items =
                                                  <ContextMenuButtonItem>[
                                                if (hasSel && _fixedMode)
                                                  ContextMenuButtonItem(
                                                    label: '设为固定标签',
                                                    onPressed: () {
                                                      final a = sel.start.clamp(
                                                          0,
                                                          controller
                                                              .text.length);
                                                      final b = sel.end.clamp(
                                                          0,
                                                          controller
                                                              .text.length);
                                                      if (b > a) {
                                                        _addFixed(a, b);
                                                        _toast(
                                                            '已固定该段，填入/速测不会影响它');
                                                      }
                                                      editableState
                                                          .hideToolbar();
                                                      setSheet(() {});
                                                    },
                                                  ),
                                                if (hasSel &&
                                                    _fixedMode &&
                                                    _fixedSegs.any((e) =>
                                                        sel.start < e.end &&
                                                        sel.end > e.start))
                                                  ContextMenuButtonItem(
                                                    label: '取消固定',
                                                    onPressed: () {
                                                      _removeFixedOverlapping(
                                                          sel.start, sel.end);
                                                      editableState
                                                          .hideToolbar();
                                                      setSheet(() {});
                                                    },
                                                  ),
                                                if (hasSel && _artistTestMode)
                                                  ContextMenuButtonItem(
                                                    label: '设为画师替换位',
                                                    onPressed: () {
                                                      final a = sel.start.clamp(
                                                          0,
                                                          controller
                                                              .text.length);
                                                      final b = sel.end.clamp(
                                                          0,
                                                          controller
                                                              .text.length);
                                                      if (b > a) {
                                                        _setSlot(a, b);
                                                        _toast(
                                                            '已设为画师替换位：$_slotText');
                                                      }
                                                      editableState
                                                          .hideToolbar();
                                                      setSheet(() {});
                                                    },
                                                  ),
                                                ...editableState
                                                    .contextMenuButtonItems,
                                              ];
                                              return AdaptiveTextSelectionToolbar
                                                  .buttonItems(
                                                anchors: editableState
                                                    .contextMenuAnchors,
                                                buttonItems: items,
                                              );
                                            },
                                          ),
                                        ),
                                      ),
                                      if (findGluedArtists(controller.text)
                                          .isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Container(
                                          padding: const EdgeInsets.fromLTRB(
                                              12, 7, 6, 7),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFFFF3E8),
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                                color: const Color(0x33E8836B)),
                                          ),
                                          child: Row(children: [
                                            const Icon(
                                                Icons.warning_amber_rounded,
                                                size: 16,
                                                color: Color(0xFFB5472A)),
                                            const SizedBox(width: 7),
                                            Expanded(
                                              child: Text(
                                                '画师名可能粘连：${findGluedArtists(controller.text).map((n) => 'artist:$n').join('、')} 名字后需空格，否则可能出鬼图',
                                                style: const TextStyle(
                                                    fontSize: 11.5,
                                                    height: 1.35,
                                                    color: Color(0xFF8A3B22)),
                                              ),
                                            ),
                                            TextButton(
                                              onPressed: () {
                                                for (final c in [
                                                  _prompt,
                                                  _uc,
                                                  _charPrompt
                                                ]) {
                                                  final fixed =
                                                      fixGluedArtists(c.text);
                                                  if (fixed != c.text) {
                                                    c.value = TextEditingValue(
                                                      text: fixed,
                                                      selection: TextSelection
                                                          .collapsed(
                                                              offset:
                                                                  fixed.length),
                                                    );
                                                  }
                                                }
                                                setSheet(() {});
                                                _saveIndex();
                                                _toast('已为画师名补空格');
                                              },
                                              child: const Text('一键修复'),
                                            ),
                                          ]),
                                        ),
                                      ],
                                    ]),
                                    // 补全悬浮层：紧贴编辑框下沿浮动，不挤压编辑区
                                    if (showCompletionLayer)
                                      Positioned(
                                        left: 0,
                                        right: 0,
                                        bottom:
                                            findGluedArtists(controller.text)
                                                    .isNotEmpty
                                                ? 62
                                                : 6,
                                        child: Container(
                                          padding: const EdgeInsets.fromLTRB(
                                              6, 2, 6, 5),
                                          decoration: BoxDecoration(
                                            color: const Color(0xE0FFFFFF),
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                                color: const Color(0xA6FFFFFF)),
                                            boxShadow: const [
                                              BoxShadow(
                                                  color: Color(0x0A000000),
                                                  blurRadius: 6,
                                                  offset: Offset(0, 2)),
                                              BoxShadow(
                                                  color: Color(0x1F000000),
                                                  blurRadius: 36,
                                                  offset: Offset(0, 14)),
                                            ],
                                          ),
                                          child: Stack(children: [
                                            Column(children: [
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    right: 26),
                                                child: _categoryRow(
                                                    category, counts, (c) {
                                                  setSheet(() => category = c);
                                                }),
                                              ),
                                              const SizedBox(height: 4),
                                              SizedBox(
                                                height: 36.0 *
                                                    max(
                                                        1,
                                                        min(
                                                            visibleSuggestions
                                                                .length,
                                                            _settings
                                                                .suggestionCount
                                                                .clamp(4, 8))),
                                                child: suggestions.isEmpty
                                                    ? const Center(
                                                        child: Text('该分类无匹配标签',
                                                            style: TextStyle(
                                                                color: kGray,
                                                                fontSize: 13)))
                                                    : NotificationListener<
                                                        ScrollNotification>(
                                                        onNotification: (n) {
                                                          // 下滑近底自动加载下一页
                                                          if (n.metrics.pixels >
                                                                  n.metrics
                                                                          .maxScrollExtent -
                                                                      180 &&
                                                              visibleCount <
                                                                  suggestions
                                                                      .length) {
                                                            setSheet(() =>
                                                                visibleCount +=
                                                                    40);
                                                          }
                                                          return false;
                                                        },
                                                        child: ListView.builder(
                                                          physics:
                                                              const ClampingScrollPhysics(),
                                                          itemCount:
                                                              visibleSuggestions
                                                                      .length +
                                                                  1,
                                                          itemBuilder:
                                                              (context, i) {
                                                            if (i >=
                                                                visibleSuggestions
                                                                    .length) {
                                                              return SizedBox(
                                                                height: 30,
                                                                child: Center(
                                                                  child: Text(
                                                                    visibleCount <
                                                                            suggestions.length
                                                                        ? '已显示 ${visibleSuggestions.length} / ${suggestions.length} · 下滑加载更多'
                                                                        : '共 ${suggestions.length} 条',
                                                                    style: const TextStyle(
                                                                        fontSize:
                                                                            11,
                                                                        color:
                                                                            kGray),
                                                                  ),
                                                                ),
                                                              );
                                                            }
                                                            final t =
                                                                visibleSuggestions[
                                                                    i];
                                                          final isWritten =
                                                              writtenSet.contains(
                                                                  t.en.toLowerCase());
                                                          final isPicked =
                                                              multiSelect
                                                                  .contains(t.en);
                                                          return InkWell(
                                                            onTap: () {
                                                              if (multiSelect
                                                                  .isNotEmpty) {
                                                                setSheet(() {
                                                                  isPicked
                                                                      ? multiSelect.remove(t.en)
                                                                      : multiSelect.add(t.en);
                                                                });
                                                              } else {
                                                                insertTag(t);
                                                              }
                                                            },
                                                            onLongPress: () =>
                                                                setSheet(() {
                                                              isPicked
                                                                  ? multiSelect.remove(t.en)
                                                                  : multiSelect.add(t.en);
                                                            }),
                                                            child: SizedBox(
                                                              height: 36,
                                                              child: Padding(
                                                                padding: const EdgeInsets
                                                                    .symmetric(
                                                                    horizontal:
                                                                        8),
                                                                child: Row(
                                                                    children: [
                                                                      Container(
                                                                        width:
                                                                            7,
                                                                        height:
                                                                            7,
                                                                        decoration:
                                                                            BoxDecoration(
                                                                          color:
                                                                              _catColor(t.category),
                                                                          shape:
                                                                              BoxShape.circle,
                                                                        ),
                                                                      ),
                                                                      const SizedBox(
                                                                          width:
                                                                              8),
                                                                      Text(t.en,
                                                                          style: const TextStyle(
                                                                              fontSize: 12.5,
                                                                              fontWeight: FontWeight.w600,
                                                                              letterSpacing: -0.25,
                                                                              color: kInk)),
                                                                      const SizedBox(
                                                                          width:
                                                                              8),
                                                                      if (_settings
                                                                          .showCnName)
                                                                        Expanded(
                                                                          child: Text(
                                                                              t.cn,
                                                                              overflow: TextOverflow.ellipsis,
                                                                              style: const TextStyle(fontSize: 12, color: kGray)),
                                                                        ),
                                                                      if (!_settings
                                                                          .showCnName)
                                                                        const Spacer(),
                                                                      if (_settings
                                                                          .showHeat)
                                                                        Text(
                                                                            t.count >= 1000
                                                                                ? '${(t.count / 1000).round()}k'
                                                                                : '${t.count}',
                                                                            style:
                                                                                const TextStyle(fontSize: 10.5, color: AppColors.ink3)),
                                                                      const SizedBox(
                                                                          width:
                                                                              6),
                                                                      Container(
                                                                        padding: const EdgeInsets
                                                                            .symmetric(
                                                                            horizontal:
                                                                                6,
                                                                            vertical:
                                                                                2),
                                                                        decoration:
                                                                            BoxDecoration(
                                                                          color:
                                                                              AppColors.fill,
                                                                          borderRadius:
                                                                              BorderRadius.circular(99),
                                                                        ),
                                                                        child: Text(
                                                                            isWritten
                                                                                ? '已写'
                                                                                : (isPicked
                                                                                    ? '已选'
                                                                                    : (t.source.isNotEmpty
                                                                                        ? t.source
                                                                                        : '精简')),
                                                                            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: kGray)),
                                                                      ),
                                                                    ]),
                                                              ),
                                                            ),
                                                          );
                                                          },
                                                        ),
                                                      ),
                                              ),
                                            ]),
                                            if (multiSelect.isNotEmpty)
                                              Positioned(
                                                bottom: 4,
                                                right: 8,
                                                child: FilledButton(
                                                  onPressed: insertMulti,
                                                  child: Text(
                                                      '插入已选 ${multiSelect.length} 个'),
                                                ),
                                              ),
                                            Positioned(
                                              top: 0,
                                              right: 0,
                                              child: GestureDetector(
                                                onTap: () => setSheet(() =>
                                                    completionDismissed = true),
                                                behavior:
                                                    HitTestBehavior.opaque,
                                                child: Container(
                                                  width: 24,
                                                  height: 24,
                                                  alignment: Alignment.center,
                                                  decoration: BoxDecoration(
                                                    color: AppColors.fill,
                                                    shape: BoxShape.circle,
                                                  ),
                                                  child: const Icon(Icons.close,
                                                      size: 13, color: kGray),
                                                ),
                                              ),
                                            ),
                                          ]),
                                        ),
                                      ),
                                  ]),
                                ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                          child: Row(children: [
                            Expanded(
                              child: Text(
                                _costText,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: _inQuota ? kBlue : kGray),
                              ),
                            ),
                            const SizedBox(width: 10),
                            SizedBox(
                                width: 184,
                                child: _generateButton(
                                    height: 48, sheetContext: context)),
                          ]),
                        ),
                      ],
                    ),
                    // 悬浮预览窗
                    if (_settings.promptFloatPreview &&
                        img != null &&
                        !floatHidden)
                      Positioned(
                        left: floatPos.dx < 0 ? null : floatPos.dx,
                        right: floatPos.dx < 0 ? 14 : null,
                        top: floatPos.dy < 0 ? 52 : floatPos.dy,
                        child: GestureDetector(
                          onPanUpdate: (d) {
                            setSheet(() {
                              final base = floatPos.dx < 0
                                  ? Offset(media.size.width - 90, 52)
                                  : floatPos;
                              floatPos = Offset(
                                (base.dx + d.delta.dx)
                                    .clamp(4, media.size.width - 84),
                                (base.dy + d.delta.dy)
                                    .clamp(4, sheetHeight * 0.5),
                              );
                            });
                          },
                          onTap: () => setSheet(() => floatBig = !floatBig),
                          onLongPress: () => setSheet(() => floatHidden = true),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 340),
                            curve: AppMotion.fluidSpring,
                            width: floatBig
                                ? media.size.width * 0.62
                                : (showCompletionLayer ? 62 : 76),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                  color: Colors.white.withOpacity(0.85),
                                  width: 1.5),
                              boxShadow: const [
                                BoxShadow(
                                    color: Color(0x33000000),
                                    blurRadius: 20,
                                    offset: Offset(0, 8)),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child: Stack(children: [
                                Opacity(
                                  opacity: showCompletionLayer ? 0.8 : 1,
                                  child: _generating
                                      ? ValueListenableBuilder<Uint8List?>(
                                          valueListenable: _streamFrameN,
                                          builder: (c, frame, _) => frame !=
                                                  null
                                              ? Image.memory(frame,
                                                  fit: BoxFit.cover,
                                                  cacheWidth: 360,
                                                  gaplessPlayback: true)
                                              : ImageFiltered(
                                                  imageFilter: ui.ImageFilter.blur(
                                                      sigmaX: 6 *
                                                              (1 -
                                                                  (_steps == 0
                                                                      ? 0
                                                                      : _genStep /
                                                                          _steps)) +
                                                          0.5,
                                                      sigmaY: 6 *
                                                              (1 -
                                                                  (_steps == 0
                                                                      ? 0
                                                                      : _genStep /
                                                                          _steps)) +
                                                          0.5),
                                                  child: Image.file(
                                                      File(img.path),
                                                      fit: BoxFit.cover,
                                                      cacheWidth: 240),
                                                ),
                                        )
                                      : Image.file(File(img.path),
                                          fit: BoxFit.cover, cacheWidth: 480),
                                ),
                                // 自动超分进程同步到悬浮窗：底部阶段条
                                ValueListenableBuilder<
                                    ({String stage, double percent})?>(
                                  valueListenable: _autoUpN,
                                  builder: (c, up, _) {
                                    if (up == null) {
                                      return const SizedBox.shrink();
                                    }
                                    final pct = up.percent;
                                    return Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: Container(
                                        color: const Color(0xD9FFFFFF),
                                        padding: const EdgeInsets.fromLTRB(
                                            7, 4, 7, 5),
                                        child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                pct >= 0
                                                    ? '超分·${up.stage} ${(pct * 100).toStringAsFixed(0)}%'
                                                    : '超分·${up.stage}中',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 9.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: kInk,
                                                    fontFeatures: [
                                                      FontFeature
                                                          .tabularFigures()
                                                    ]),
                                              ),
                                              const SizedBox(height: 3),
                                              LinearProgressIndicator(
                                                value: pct >= 0
                                                    ? pct.clamp(0.0, 1.0)
                                                    : null,
                                                minHeight: 2.5,
                                                backgroundColor: AppColors.fill,
                                                color: kBlue,
                                                borderRadius:
                                                    BorderRadius.circular(99),
                                              ),
                                            ]),
                                      ),
                                    );
                                  },
                                ),
                              ]),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(_saveIndex);
  }

  /// 中文同音容错：把输入汉字转全拼再查拼音索引（同音字也能命中）。
  String? _homophonePinyin(String segment) {
    final py = PinyinDataManager.instance;
    if (!py.downloaded) return null;
    if (!RegExp(r'[\u4e00-\u9fff]').hasMatch(segment)) return null;
    final buf = StringBuffer();
    for (final ch in segment.split('')) {
      final r = py.readings[ch];
      if (r == null) return null;
      buf.write(r.split(',').first);
    }
    final out = buf.toString();
    return out.length >= 2 ? out : null;
  }

  /// 补全行长按：标签详情；无中文译名时 ECDICT 替补释义（标注来源）。
  Future<void> _showTagInfo(BuildContext context, TagItem t) async {
    TagItem? ec;
    if (t.cn.isEmpty && t.source != 'ECDICT') {
      ec = await EcdictManager.instance.lookup(t.en);
    }
    if (!context.mounted) return;
    final body = <String>[
      if (t.cn.isNotEmpty) t.cn,
      if (t.note.isNotEmpty) t.note,
      if (ec != null) 'ECDICT 替补释义：\n${ec.note}',
      if (t.cn.isEmpty && ec == null)
        EcdictManager.instance.downloaded
            ? '标签库与 ECDICT 均无此词释义'
            : '标签库无中文译名；下载 ECDICT 后可替补释义（设置→智能补全）',
    ].join('\n\n');
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.en),
        content: SingleChildScrollView(
          child: Text(
            '${categoryName(t.category)} · 来源 ${t.source.isEmpty ? '精简' : t.source}'
            '${t.count > 0 ? ' · 热度 ${t.count}' : ''}\n\n$body',
            style: const TextStyle(fontSize: 13.5, height: 1.5),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }

  Color _catColor(int c) {
    switch (c) {
      case 1:
        return AppColors.catArtist;
      case 3:
        return AppColors.catCopyright;
      case 4:
        return AppColors.catCharacter;
      case 5:
        return AppColors.catMeta;
      default:
        return kBlue;
    }
  }

  Widget _categoryRow(
      int? selected, Map<int, int> counts, ValueChanged<int?> onPick) {
    final total = counts.values.fold<int>(0, (a, b) => a + b);
    return DragChips<int?>(
      items: [
        (null, '全部', total, null),
        (4, '角色', counts[4] ?? 0, _catColor(4)),
        (1, '画师', counts[1] ?? 0, _catColor(1)),
        (3, '版权', counts[3] ?? 0, _catColor(3)),
        (0, '常规', counts[0] ?? 0, _catColor(0)),
        (5, '元数据', counts[5] ?? 0, _catColor(5)),
      ],
      selected: selected,
      onChanged: onPick,
    );
  }

  Widget _tabBar(int tab, ValueChanged<int> onPick) {
    return DragSegmented<int>(
      items: const [(0, '正面'), (1, '负面'), (2, '角色'), (3, '参数')],
      selected: tab,
      onChanged: onPick,
    );
  }

  Widget _presetPreview(String text) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 7),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.fill,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(text,
          style: const TextStyle(
              fontSize: 11, color: kGray, height: 1.5)),
    );
  }

  Widget _paramsTab(StateSetter setSheet) {
    void update(VoidCallback fn) {
      setState(fn);
      setSheet(() {});
      _persistParams(); // 参数页任何改动都记忆，重启保留
    }

    const labelStyle =
        TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kGray);
    const valueStyle = TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: kBlue,
        fontFeatures: [FontFeature.tabularFigures()]);

    Widget chip(String label, bool active, VoidCallback onTap) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          height: 34,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: active ? kBlue.withOpacity(0.10) : AppColors.fill,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: active ? kBlue.withOpacity(0.45) : Colors.transparent,
                width: 1),
          ),
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? kBlue : kInk)),
        ),
      );
    }

    Widget chipRow(List<Widget> chips) {
      return Row(children: [
        for (var i = 0; i < chips.length; i++) ...[
          if (i > 0) const SizedBox(width: 7),
          Expanded(child: chips[i]),
        ],
      ]);
    }

    Widget sliderRow(String label, String value, Widget slider) {
      return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Row(children: [
          Text(label, style: labelStyle),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: kBlue.withOpacity(0.10),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(value, style: valueStyle),
          ),
        ]),
        SizedBox(height: 30, child: slider),
      ]);
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
      children: [
        const Text('尺寸', style: labelStyle),
        const SizedBox(height: 7),
        // 与主页分辨率快捷小窗共用 kSizeOptions，任一处切换另一处同步
        for (var r = 0; r < kSizeOptions.length; r += 2) ...[
          if (r > 0) const SizedBox(height: 7),
          chipRow([
            for (final s in kSizeOptions.skip(r).take(2))
              chip(
                  '${s.label} ${s.dims}',
                  _width == s.width && _height == s.height,
                  () => update(() {
                        _width = s.width;
                        _height = s.height;
                      })),
          ]),
        ],
        const SizedBox(height: 16),
        sliderRow(
          '步数',
          '$_steps',
          Slider(
            value: _steps.toDouble(),
            min: 10,
            max: 40,
            divisions: 30,
            activeColor: kBlue,
            onChanged: (v) => update(() => _steps = v.round()),
          ),
        ),
        const SizedBox(height: 8),
        sliderRow(
          'CFG',
          _cfg.toStringAsFixed(1),
          Slider(
            value: _cfg,
            min: 1,
            max: 10,
            divisions: 18,
            activeColor: kBlue,
            onChanged: (v) => update(() => _cfg = v),
          ),
        ),
        const SizedBox(height: 14),
        const Text('采样器', style: labelStyle),
        const SizedBox(height: 7),
        chipRow([
          chip('Euler Ancestral', _sampler == 'k_euler_ancestral',
              () => update(() => _sampler = 'k_euler_ancestral')),
          chip('DPM++ 2M', _sampler == 'k_dpmpp_2m',
              () => update(() => _sampler = 'k_dpmpp_2m')),
          chip('Euler', _sampler == 'k_euler',
              () => update(() => _sampler = 'k_euler')),
        ]),
        const SizedBox(height: 16),
        // 官方质量预设：正面与负面分开独立选择，生成时自动拼接，
        // 不改写提示词、负面文本与固定标签；内容随当前模型切换。
        const Text('官方质量预设 · 正面', style: labelStyle),
        const SizedBox(height: 7),
        chipRow([
          for (final q in qualityOptionsFor(_model.id))
            chip(qualityLabel(q), effectiveQuality(_model.id, _quality) == q,
                () => update(() => _quality = q)),
        ]),
        if (!_model.isV5)
          const Padding(
            padding: EdgeInsets.only(top: 5),
            child: Text('V4.5 官方无 Light 档，只有 Standard',
                style: TextStyle(fontSize: 11, color: kGray)),
          ),
        _presetPreview(
            effectiveQuality(_model.id, _quality) == 'off'
                ? '不添加官方正面质量词'
                : '生成时拼到正面末尾：${officialQualitySuffix(_model.id, _quality)}'),
        const SizedBox(height: 14),
        const Text('官方质量预设 · 负面 UC', style: labelStyle),
        const SizedBox(height: 7),
        for (var r = 0; r < ucPresetOptionsFor(_model.id).length; r += 3) ...[
          if (r > 0) const SizedBox(height: 7),
          chipRow([
            for (final u in ucPresetOptionsFor(_model.id).skip(r).take(3))
              chip(
                  ucPresetLabel(u),
                  effectiveUcPreset(_model.id, _ucPreset) == u,
                  () => update(() => _ucPreset = u)),
            // 末行不足三枚时补空位保持等宽
            for (var i = ucPresetOptionsFor(_model.id).skip(r).take(3).length;
                i < 3;
                i++)
              const SizedBox.shrink(),
          ]),
        ],
        if (_model.id == 'nai-diffusion-4-5-curated')
          const Padding(
            padding: EdgeInsets.only(top: 5),
            child: Text('V4.5 Curated 官方无兽人聚焦档',
                style: TextStyle(fontSize: 11, color: kGray)),
          ),
        _presetPreview(
            effectiveUcPreset(_model.id, _ucPreset) == 'none'
                ? '不添加官方负面预设，只用你的负面文本'
                : '生成时拼到负面最前：${officialUcPrefix(_model.id, _ucPreset)}'),
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('预设只在生成时拼接，不改写你的提示词、负面与固定标签；选择会被记忆。',
              style: TextStyle(fontSize: 11, color: kGray, height: 1.45)),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
          decoration: BoxDecoration(
            color: AppColors.fill,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(children: [
            const Text('种子', style: labelStyle),
            const SizedBox(width: 10),
            Expanded(
              child: Text('$_seed',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13,
                      color: kInk,
                      fontFeatures: [FontFeature.tabularFigures()])),
            ),
            Text(_seedLocked ? '已锁定' : '未锁定',
                style: TextStyle(
                    fontSize: 12, color: _seedLocked ? kBlue : kGray)),
            const SizedBox(width: 5),
            IosSwitch(
              compact: true,
              value: _seedLocked,
              onChanged: (v) => update(() => _seedLocked = v),
            ),
          ]),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class SettingsPage extends StatefulWidget {
  final VoidCallback onAccountsChanged;
  final VoidCallback onSettingsChanged;
  const SettingsPage({
    super.key,
    required this.onAccountsChanged,
    required this.onSettingsChanged,
  });
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> with WidgetsBindingObserver {
  final _secure = const FlutterSecureStorage();
  double? _dictProgress;
  String? _dictStatus;
  double? _ameProgress;
  String? _ameStatus;
  double? _pyProgress;
  String? _pyStatus;
  double? _ecProgress;
  String? _ecStatus;
  final _codexUrl = TextEditingController();
  late final _customApiBaseC =
      TextEditingController(text: _settings.customApiBase);
  bool _danSaved = false;
  bool _gelSaved = false;
  bool _codexBusy = false;
  String? _codexStatus;
  BackgroundPermState? _bgPerm;

  AppSettings get _settings => SettingsStore.instance.settings;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadBooruAccounts();
    _loadBgPerm();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从系统设置跳回来时刷新权限状态（通知/电池白名单可能刚改）
    if (state == AppLifecycleState.resumed) _loadBgPerm();
  }

  Future<void> _loadBgPerm() async {
    final perm = await BackgroundGen.checkPermissions();
    if (mounted && perm != null) setState(() => _bgPerm = perm);
  }

  /// 后台保护权限行：状态徽章（已启用蓝/未启用橙）+ 点按跳转启用。
  Widget _bgPermRow({
    required String title,
    required String subtitle,
    required bool? enabled,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 15, letterSpacing: -0.15, color: kInk)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: const TextStyle(
                          fontSize: 12, height: 1.35, color: kGray)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: enabled == true
                    ? kBlue.withOpacity(0.10)
                    : const Color(0xFFFF9500).withOpacity(0.12),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                enabled == null ? '检测中' : (enabled ? '已启用' : '未启用'),
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: enabled == true ? kBlue : const Color(0xFFB25E00)),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, size: 18, color: kGray),
          ]),
        ),
      ),
    );
  }

  Future<void> _loadBooruAccounts() async {
    final danLogin = await _secure.read(key: 'danbooru_login');
    final danLogged = (danLogin?.isNotEmpty ?? false);
    final danKey = await _secure.read(key: 'danbooru_api_key');
    final gelId = await _secure.read(key: 'gelbooru_user_id');
    final gelKey = await _secure.read(key: 'gelbooru_api_key');
    if (!mounted) return;
    setState(() {
      _danSaved = danLogged && (danKey?.isNotEmpty ?? false);
      _gelSaved = (gelId?.isNotEmpty ?? false) && (gelKey?.isNotEmpty ?? false);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _codexUrl.dispose();
    super.dispose();
  }


  /// 切换 API 站点：第三方需二次确认风险，确认后持久化并刷新额度。
  Future<void> _pickApiSite(String site) async {
    if (_settings.apiSite == site) return;
    if (site != 'official') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('切换到第三方站点？'),
          content: const Text(
              '你的 Token 与提示词将发送给该第三方站点运营方，对方理论上可留存或滥用，账号安全风险自担。额度查询等官方接口可能不支持。确定切换吗？'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            FilledButton(
                style: FilledButton.styleFrom(backgroundColor: kBlue),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('我已知晓，切换')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    _settings.apiSite = site;
    await _saveSettings();
    if (!mounted) return;
    setState(() {});
    widget.onAccountsChanged();
    _snack(site == 'official' ? '已切回 NovelAI 官方站点' : '已切换 API 站点，生成请求将发往第三方');
  }

  Future<void> _saveCustomApiBase() async {
    var raw = _customApiBaseC.text.trim();
    if (raw.isNotEmpty && !raw.contains('://')) raw = 'https://$raw';
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.isEmpty) {
      _snack('Base URL 无效，请填 https:// 开头的完整地址');
      return;
    }
    _settings.customApiBase = raw.replaceAll(RegExp(r'/+$'), '');
    await _saveSettings();
    if (!mounted) return;
    setState(() {});
    widget.onAccountsChanged();
    _snack('自定义 API 地址已保存');
  }

  void _snack(String msg) {
    showTopToast(context, msg);
  }

  Future<void> _manualCheckUpdate() async {
    showTopToast(context, '正在检查更新…');
    final result = await UpdateChecker.checkDetailed(preview: _settings.previewUpdate);
    if (!mounted) return;
    if (result.status != UpdateCheckStatus.updateAvailable) {
      showTopToast(
          context,
          switch (result.status) {
            UpdateCheckStatus.upToDate => '已是最新版 v$kAppVersion',
            UpdateCheckStatus.noApkYet =>
              '发现新版本 ${result.remoteTag}，安装包还在上传，稍后再试',
            _ => '检查更新失败，请确认网络后重试',
          });
      return;
    }
    final info = result.info!;
    final sizeMb = info.apkSize > 0
        ? ' · ${(info.apkSize / 1048576).toStringAsFixed(1)} MB'
        : '';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('发现新版本 ${info.tag}${info.prerelease ? '（预览版）' : ''}'),
        content: SingleChildScrollView(
          child: Text(
              '当前 v$kAppVersion$sizeMb\n\n${info.notes.isEmpty ? '更新内容见 GitHub Release。' : info.notes}'),
        ),
        actions: [
          TextButton(
              onPressed: () async {
                _settings.lastUpdatePromptVersion = info.version;
                await SettingsStore.instance.save();
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('忽略此版本')),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('稍后')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBlue),
            onPressed: () {
              Navigator.pop(context);
              _downloadAndInstall(info);
            },
            child: const Text('下载更新'),
          ),
        ],
      ),
    );
  }

  Future<void> _downloadAndInstall(ReleaseInfo info) async {
    final progress = ValueNotifier<double>(0);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('正在下载 ${info.tag}'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, __) =>
              Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: v > 0 ? v : null, color: kBlue),
            const SizedBox(height: 12),
            Text(v > 0 ? '${(v * 100).toStringAsFixed(0)}%' : '连接中…'),
          ]),
        ),
      ),
    );
    try {
      final apk = await UpdateChecker.download(info,
          onProgress: (v) => progress.value = v);
      if (!mounted) return;
      Navigator.pop(context);
      final r = await UpdateChecker.install(apk);
      if (!mounted) return;
      if (r == 'need_permission') {
        showTopToast(context, '已打开安装权限设置，允许后回来再点「检查更新」即可安装');
      } else if (r == 'error') {
        showTopToast(context, '调起安装失败，可到 GitHub Release 手动下载');
      }
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      showTopToast(context, '下载失败：$e');
    } finally {
      progress.dispose();
    }
  }

  Future<void> _saveSettings() async {
    await SettingsStore.instance.save();
    widget.onSettingsChanged();
    if (mounted) setState(() {});
  }

  Future<void> _downloadDict() async {
    setState(() {
      _dictProgress = 0;
      _dictStatus = '下载中…';
    });
    try {
      await DictManager.instance.download((p) {
        if (mounted) setState(() => _dictProgress = p);
      });
      DictManager.instance.ensurePinyinIndex();
      if (mounted) {
        setState(() {
          _dictProgress = null;
          _dictStatus = '完整词库已就绪 · ${DictManager.instance.count} 条标签';
        });
        _snack('词库下载完成，补全已切换完整版');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _dictProgress = null;
          _dictStatus = '$e';
        });
      }
    }
  }

  Future<void> _checkDictUpdate() async {
    setState(() => _dictStatus = '检查更新中…');
    try {
      final has = await DictManager.instance.checkUpdate();
      if (!mounted) return;
      if (has) {
        setState(() => _dictStatus = '有新版词库，正在下载…');
        await _downloadDict();
      } else {
        setState(() => _dictStatus = '已是最新版');
      }
    } catch (e) {
      if (mounted) setState(() => _dictStatus = '检查失败：$e');
    }
  }

  Future<void> _downloadAme() async {
    setState(() {
      _ameProgress = 0;
      _ameStatus = '下载中…';
    });
    try {
      await AmenoriraManager.instance.download((p) {
        if (mounted) setState(() => _ameProgress = p);
      });
      AmenoriraManager.instance.ensurePinyinIndex();
      if (mounted) {
        setState(() {
          _ameProgress = null;
          _ameStatus =
              '已就绪 · ${AmenoriraManager.instance.count} 条标签（中文译名+别名+注释）';
        });
        _snack('amenorira 标签库下载完成');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _ameProgress = null;
          _ameStatus = '$e';
        });
      }
    }
  }

  Future<void> _checkAmeUpdate() async {
    setState(() => _ameStatus = '检查更新中…');
    try {
      final has = await AmenoriraManager.instance.checkUpdate();
      if (!mounted) return;
      if (has) {
        setState(() => _ameStatus = '有新版标签库，正在下载…');
        await _downloadAme();
      } else {
        setState(() => _ameStatus = '已是最新版');
      }
    } catch (e) {
      if (mounted) setState(() => _ameStatus = '检查失败：$e');
    }
  }

  Future<void> _downloadPinyin() async {
    setState(() {
      _pyProgress = 0;
      _pyStatus = '下载中…';
    });
    try {
      await PinyinDataManager.instance.download((p) {
        if (mounted) setState(() => _pyProgress = p);
      });
      if (mounted) {
        setState(() {
          _pyProgress = null;
          _pyStatus =
              '已就绪 · ${PinyinDataManager.instance.count} 字（多音字全读音），正在为标签库构建拼音索引…';
        });
        _snack('拼音数据下载完成');
      }
      await DictManager.instance.ensurePinyinIndex();
      await AmenoriraManager.instance.ensurePinyinIndex();
      if (mounted) {
        setState(() => _pyStatus =
            '已就绪 · ${PinyinDataManager.instance.count} 字 · 标签库拼音全拼/首字母补全已生效');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _pyProgress = null;
          _pyStatus = '$e';
        });
      }
    }
  }

  Future<void> _checkPinyinUpdate() async {
    setState(() => _pyStatus = '检查更新中…');
    try {
      final has = await PinyinDataManager.instance.checkUpdate();
      if (!mounted) return;
      if (has) {
        setState(() => _pyStatus = '有新版拼音数据，正在下载…');
        await _downloadPinyin();
      } else {
        setState(() => _pyStatus = '已是最新版');
      }
    } catch (e) {
      if (mounted) setState(() => _pyStatus = '检查失败：$e');
    }
  }

  Future<void> _downloadEcdict() async {
    setState(() {
      _ecProgress = 0;
      _ecStatus = '下载中…';
    });
    try {
      await EcdictManager.instance.download((p) {
        if (mounted) setState(() => _ecProgress = p);
      });
      if (mounted) {
        setState(() {
          _ecProgress = null;
          _ecStatus = '已就绪 · ${EcdictManager.instance.count} 条词条（替补释义/中文反查）';
        });
        _snack('ECDICT 词典下载完成');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _ecProgress = null;
          _ecStatus = '$e';
        });
      }
    }
  }

  Future<void> _checkEcdictUpdate() async {
    setState(() => _ecStatus = '检查更新中…');
    try {
      final has = await EcdictManager.instance.checkUpdate();
      if (!mounted) return;
      if (has) {
        setState(() => _ecStatus = '有新版词典，正在下载…');
        await _downloadEcdict();
      } else {
        setState(() => _ecStatus = '已是最新版');
      }
    } catch (e) {
      if (mounted) setState(() => _ecStatus = '检查失败：$e');
    }
  }

  Future<void> _addAccount() async {
    final nameC = TextEditingController();
    final tokenC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('添加 NovelAI 账号'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: nameC,
            decoration: const InputDecoration(labelText: '账号名称'),
          ),
          TextField(
            controller: tokenC,
            obscureText: true,
            decoration: const InputDecoration(
                labelText: 'Persistent API Token', hintText: '只存本机安全存储，掩码显示'),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBlue),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('添加并切换'),
          ),
        ],
      ),
    );
    if (ok == true) {
      if (tokenC.text.trim().isEmpty) {
        _snack('Token 不能为空');
        return;
      }
      await AccountManager.instance.add(
          nameC.text.trim().isEmpty ? '账号' : nameC.text.trim(),
          tokenC.text.trim());
      widget.onAccountsChanged();
      if (mounted) setState(() {});
      _snack('账号已添加并切换');
    }
  }

  Future<void> _importCodexUrl() async {
    final url = _codexUrl.text.trim();
    if (url.isEmpty) {
      _snack('先填数据包 URL');
      return;
    }
    setState(() {
      _codexBusy = true;
      _codexStatus = '下载解析中…';
    });
    try {
      final n = await CodexManager.instance.importFromUrl(url);
      if (mounted) {
        setState(() => _codexStatus = '法典已导入 $n 条词条，补全与预设可搜');
        _snack('法典导入完成 $n 条');
      }
    } catch (e) {
      if (mounted) setState(() => _codexStatus = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _codexBusy = false);
    }
  }

  Future<void> _importCodexFile() async {
    try {
      final result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      final path = result?.path;
      if (path == null) return;
      setState(() {
        _codexBusy = true;
        _codexStatus = '解析中…';
      });
      final n = await CodexManager.instance.importFromFile(File(path));
      if (mounted) {
        setState(() => _codexStatus = '法典已导入 $n 条词条，补全与预设可搜');
        _snack('法典导入完成 $n 条');
      }
    } catch (e) {
      if (mounted) setState(() => _codexStatus = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _codexBusy = false);
    }
  }

  Widget _accountField(TextEditingController c, String label,
      {bool obscure = false, String? hint}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: c,
        obscureText: obscure,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          filled: true,
          fillColor: kCard,
          isDense: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  Widget _section(String title,
      {required List<Widget> children,
      EdgeInsetsGeometry innerPadding = EdgeInsets.zero}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 22, 16, 7),
        child: Text(title,
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.6,
                color: AppColors.ink2)),
      ),
      Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.88),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: innerPadding,
          child: Column(children: children),
        ),
      ),
    ]);
  }

  Widget _pad(Widget child) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 12), child: child);

  @override
  Widget build(BuildContext context) {
    final accounts = AccountManager.instance.accounts;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: const Text('设置',
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.34)),
        toolbarHeight: 56,
        titleSpacing: 16,
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: kInk,
        automaticallyImplyLeading: false,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: IconButton(
              tooltip: '关闭',
              style: IconButton.styleFrom(
                  backgroundColor: AppColors.fill,
                  fixedSize: const Size(34, 34),
                  minimumSize: const Size(34, 34),
                  padding: EdgeInsets.zero),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close, size: 17, color: kGray),
            ),
          ),
        ],
      ),
      body: ListView(
        physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics()),
        cacheExtent: 600,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 44),
        children: [
          _section('NovelAI 账号',
              innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              children: [
                if (accounts.isEmpty)
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                        '尚未添加账号，在 NovelAI 官网生成 Persistent API Token 后添加。',
                        style: TextStyle(fontSize: 13.5, color: kGray)),
                  )
                else
                  AccountSwitcher(
                    accounts: accounts,
                    activeId: AccountManager.instance.activeId,
                    onSwitch: (id) async {
                      await AccountManager.instance.switchTo(id);
                      widget.onAccountsChanged();
                      if (mounted) setState(() {});
                    },
                    onAdd: _addAccount,
                    onDelete: (account) async {
                      await AccountManager.instance.remove(account.id);
                      widget.onAccountsChanged();
                      if (mounted) setState(() {});
                      _snack('已删除账号「${account.name}」');
                    },
                  ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _addAccount,
                    child: const Text('添加账号'),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                    'Token 只保存在本机安全存储，界面掩码显示，不会上传第三方，也不会写进源码。长按账号胶囊拖动可切换。',
                    style: TextStyle(fontSize: 12, color: kGray)),
              ]),
          _section('API 站点', children: [
            _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('请求发送到', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 4),
              Text('当前：${ApiSite.label}（${ApiSite.base}）',
                  style: const TextStyle(fontSize: 12.5, color: kGray)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final site in const [
                  ('official', 'NovelAI 官方'),
                  ('pkppkq', 'nai.pkppkq.bond'),
                  ('pkppkq-direct', 'nai-direct.pkppkq.bond'),
                  ('custom', '自定义'),
                ])
                  ChoiceChip(
                    label: Text(site.$2),
                    selected: _settings.apiSite == site.$1,
                    selectedColor: kBlue.withOpacity(0.10),
                    backgroundColor: Colors.white,
                    side: BorderSide(
                        color: _settings.apiSite == site.$1
                            ? kBlue.withOpacity(0.30)
                            : AppColors.line),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(99)),
                    labelStyle: TextStyle(
                        fontSize: 12.5,
                        fontWeight: _settings.apiSite == site.$1
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color:
                            _settings.apiSite == site.$1 ? kBlue : kGray),
                    onSelected: (_) => _pickApiSite(site.$1),
                  ),
              ]),
              if (_settings.apiSite == 'custom') ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _customApiBaseC,
                  decoration: const InputDecoration(
                    labelText: '自定义 Base URL',
                    hintText: 'https://example.com',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onSubmitted: (_) => _saveCustomApiBase(),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _saveCustomApiBase,
                    child: const Text('保存自定义地址'),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              const Text(
                  '风险提示：选择第三方站点后，你的 Token 与提示词会发送给该站点运营方，对方理论上可留存或滥用；额度查询等官方接口第三方可能不支持（生成不受影响）。默认官方，仅在你主动选择时启用，账号安全风险自担。',
                  style: TextStyle(fontSize: 12, height: 1.45, color: kGray)),
            ])),
          ]),
          _section('生成与显示', children: [
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('生成取消方式', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 10),
              DragSegmented<CancelMode>(
                items: [
                  for (final m in CancelMode.values) (m, m.label),
                ],
                selected: _settings.cancelMode,
                onChanged: (m) {
                  _settings.cancelMode = m;
                  _saveSettings();
                },
              ),
            ])),
            settingDivider,
            SettingSwitchRow(
              title: '生成后自动收起提示词抽屉',
              value: _settings.autoCollapseSheet,
              onChanged: (v) {
                _settings.autoCollapseSheet = v;
                _saveSettings();
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '显示 V5 额度',
              value: _settings.showQuota,
              onChanged: (v) {
                _settings.showQuota = v;
                _saveSettings();
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '历史圆点指示',
              value: _settings.showDots,
              onChanged: (v) {
                _settings.showDots = v;
                _saveSettings();
              },
            ),
            settingDivider,
            _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('圆点显示数量', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 4),
              const Text('圆点窗口随当前图滑动，当前胶囊居中',
                  style: TextStyle(fontSize: 12.5, color: kGray)),
              const SizedBox(height: 10),
              DragSegmented<int>(
                items: const [(3, '3'), (5, '5'), (7, '7'), (9, '9')],
                selected: _settings.dotsWindow,
                onChanged: (v) {
                  _settings.dotsWindow = v;
                  _saveSettings();
                  setState(() {});
                },
              ),
            ])),
            settingDivider,
            SettingSwitchRow(
              title: '界面感知图片',
              subtitle: '氛围与胶囊色温随当前图片呼吸过渡',
              value: _settings.ambientTint,
              onChanged: (v) {
                _settings.ambientTint = v;
                _saveSettings();
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '提示词悬浮预览',
              subtitle: '打开提示词页时右上角悬浮显示效果图',
              value: _settings.promptFloatPreview,
              onChanged: (v) {
                _settings.promptFloatPreview = v;
                _saveSettings();
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '流式生成预览',
              subtitle: '生成中实时显示中间帧，逐步清晰；失败自动降级普通生成',
              value: _settings.streamPreview,
              onChanged: (v) {
                _settings.streamPreview = v;
                _saveSettings();
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '水苍玉看板娘',
              subtitle: '主页右下 Q 版陪伴小人、空状态与关于页展示',
              value: _settings.showMascot,
              onChanged: (v) {
                _settings.showMascot = v;
                _saveSettings();
                setState(() {});
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '高刷新率',
              subtitle: '使用屏幕最高刷新率（如 120Hz），滑动动画更流畅',
              value: _settings.highRefreshRate,
              onChanged: (v) {
                _settings.highRefreshRate = v;
                applyHighRefreshRate(v);
                _saveSettings();
              },
            ),
            settingDivider,
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('默认尺寸', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 10),
              LayoutBuilder(builder: (context, c) {
                final w = (c.maxWidth - 8) / 2;
                return Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final size in [
                    (832, 1216, '竖 832×1216'),
                    (1216, 832, '横 1216×832'),
                    (1024, 1024, '方 1024×1024'),
                    (832, 1536, '长 832×1536'),
                  ])
                    SizedBox(
                        width: w,
                        child: ChoiceChip(
                          label: SizedBox(
                              width: double.infinity,
                              child:
                                  Text(size.$3, textAlign: TextAlign.center)),
                          selected: _settings.defaultWidth == size.$1 &&
                              _settings.defaultHeight == size.$2,
                          selectedColor: kBlue.withOpacity(0.10),
                          backgroundColor: Colors.white,
                          side: BorderSide(
                              color: _settings.defaultWidth == size.$1 &&
                                      _settings.defaultHeight == size.$2
                                  ? kBlue.withOpacity(0.30)
                                  : AppColors.line),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(99)),
                          labelStyle: TextStyle(
                              fontSize: 12.5,
                              fontWeight: _settings.defaultWidth == size.$1 &&
                                      _settings.defaultHeight == size.$2
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: _settings.defaultWidth == size.$1 &&
                                      _settings.defaultHeight == size.$2
                                  ? kBlue
                                  : kGray),
                          onSelected: (_) {
                            _settings.defaultWidth = size.$1;
                            _settings.defaultHeight = size.$2;
                            _saveSettings();
                          },
                        )),
                ]);
              }),
            ])),
            settingDivider,
            _pad(Column(children: [
              Row(children: [
                const Text('默认步数', style: TextStyle(fontSize: 15)),
                const Spacer(),
                Text('${_settings.defaultSteps}',
                    style: const TextStyle(
                        color: kBlue,
                        fontFeatures: [FontFeature.tabularFigures()])),
              ]),
              Slider(
                value: _settings.defaultSteps.toDouble(),
                min: 10,
                max: 40,
                divisions: 30,
                activeColor: kBlue,
                onChanged: (v) {
                  _settings.defaultSteps = v.round();
                  setState(() {});
                },
                onChangeEnd: (_) => _saveSettings(),
              ),
            ])),
          ]),
          _section('后台生成', children: [
            SettingSwitchRow(
              title: '后台生成保护',
              subtitle: '生成全程常驻通知保活，切后台或锁屏不中断；含自动超分',
              value: _settings.backgroundGenerate,
              onChanged: (v) async {
                _settings.backgroundGenerate = v;
                _saveSettings();
                if (v) {
                  // 首次开启主动申请通知权限
                  _settings.notifyPermAsked = true;
                  await SettingsStore.instance.save();
                  final ok =
                      await BackgroundGen.requestNotificationPermission();
                  await _loadBgPerm();
                  if (mounted && !ok) {
                    _snack('通知权限未授予，后台进度与完成提醒将无法显示，可在下方跳转开启');
                  }
                }
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '完成通知',
              subtitle: '后台生成完成或失败时发手机通知（带缩略图）；在应用内时不弹',
              value: _settings.notifyOnComplete,
              onChanged: (v) {
                _settings.notifyOnComplete = v;
                _saveSettings();
              },
            ),
            settingDivider,
            _bgPermRow(
              title: '通知权限',
              subtitle: '进度常驻通知与完成提醒都需要；点按申请或跳转系统设置开启',
              enabled: _bgPerm?.notifications,
              onTap: () async {
                if (_bgPerm?.notifications == true) {
                  await BackgroundGen.openNotificationSettings();
                } else {
                  // 先主动申请运行时权限；已被拒绝不再弹框时跳系统设置
                  final ok =
                      await BackgroundGen.requestNotificationPermission();
                  await _loadBgPerm();
                  if (!ok && mounted) {
                    _snack('系统未弹出授权框，正在跳转通知设置手动开启');
                    await BackgroundGen.openNotificationSettings();
                  }
                }
                _loadBgPerm();
              },
            ),
            settingDivider,
            _bgPermRow(
              title: '应用权限（通知+相册）',
              subtitle: '一次补开通知与相册权限；系统不再弹框时跳转应用设置手动开启',
              enabled: null,
              onTap: () async {
                final r = await BackgroundGen.requestStartupPermissions();
                await _loadBgPerm();
                if (mounted &&
                    (r['notifications'] != true || r['media'] != true)) {
                  _snack('仍有权限未授予，正在跳转应用设置手动开启');
                  await BackgroundGen.openAppSettings();
                }
              },
            ),
            settingDivider,
            _bgPermRow(
              title: '电池优化白名单',
              subtitle: '允许应用在后台持续运行，不被省电策略冻结；点按跳转启用',
              enabled: _bgPerm?.batteryWhitelist,
              onTap: () async {
                await BackgroundGen.openBatterySettings();
                _loadBgPerm();
              },
            ),
            settingDivider,
            _bgPermRow(
              title: '自启动 / 后台运行',
              subtitle: _bgPerm?.isXiaomi == true
                  ? '澎湃 OS 需额外允许自启动与后台运行：点按跳自启动管理，另在最近任务里给本应用加锁'
                  : '部分机型需在系统设置允许自启动与后台运行；点按跳转应用设置',
              enabled: null,
              onTap: () async {
                if (_bgPerm?.isXiaomi == true) {
                  await BackgroundGen.openAutostartSettings();
                } else {
                  await BackgroundGen.openAppSettings();
                }
              },
            ),
            _pad(const Text(
                '说明：后台生成靠前台服务常驻通知保活，生成期间通知栏会显示进度。澎湃 OS 还建议：设置 → 应用设置 → 本应用 → 省电策略选「无限制」，并在最近任务界面下拉给本应用加锁，避免被一键清理杀掉。',
                style: TextStyle(fontSize: 12, height: 1.45, color: kGray))),
          ]),
          _section('保存与导出', children: [
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('默认格式', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 4),
              const Text('保存到相册与导出文件都按此格式；超分图转码不带元数据',
                  style: TextStyle(fontSize: 12.5, color: kGray)),
              const SizedBox(height: 10),
              DragSegmented<String>(
                items: const [
                  ('png', 'PNG'),
                  ('jpg', 'JPG'),
                  ('webp', 'WebP'),
                ],
                selected: _settings.exportFormat,
                onChanged: (f) {
                  _settings.exportFormat = f;
                  _saveSettings();
                  setState(() {});
                },
              ),
            ])),
            if (_settings.exportFormat != 'png') ...[
              settingDivider,
              _pad(Column(children: [
                Row(children: [
                  const Text('导出质量', style: TextStyle(fontSize: 15)),
                  const Spacer(),
                  Text('${_settings.exportQuality}',
                      style: const TextStyle(
                          color: kBlue,
                          fontFeatures: [FontFeature.tabularFigures()])),
                ]),
                Slider(
                  value: _settings.exportQuality.toDouble(),
                  min: 50,
                  max: 100,
                  divisions: 50,
                  activeColor: kBlue,
                  onChanged: (v) {
                    _settings.exportQuality = v.round();
                    setState(() {});
                  },
                  onChangeEnd: (_) => _saveSettings(),
                ),
              ])),
            ],
          ]),
          _section('智能补全', children: [
            SettingSwitchRow(
              title: '智能补全',
              subtitle: '编辑提示词时按中文 / 拼音 / 首字母 / 英文实时建议',
              value: _settings.completionEnabled,
              onChanged: (v) {
                _settings.completionEnabled = v;
                _saveSettings();
              },
            ),
            settingDivider,
            _pad(Column(children: [
              Row(children: [
                const Text('补全列表高度', style: TextStyle(fontSize: 15)),
                const Spacer(),
                Text('${_settings.suggestionCount} 行',
                    style: const TextStyle(color: kBlue)),
              ]),
              Slider(
                value: _settings.suggestionCount.toDouble(),
                min: 4,
                max: 8,
                divisions: 4,
                activeColor: kBlue,
                onChanged: (v) {
                  _settings.suggestionCount = v.round();
                  setState(() {});
                },
                onChangeEnd: (_) => _saveSettings(),
              ),
            ])),
            settingDivider,
            SettingSwitchRow(
              title: '显示中文译名',
              value: _settings.showCnName,
              onChanged: (v) {
                _settings.showCnName = v;
                _saveSettings();
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '显示热度',
              value: _settings.showHeat,
              onChanged: (v) {
                _settings.showHeat = v;
                _saveSettings();
              },
            ),
            settingDivider,
            SettingSwitchRow(
              title: '启用法典补全',
              subtitle: '已导入法典词条时在补全里带「法典」标出现',
              value: _settings.codexEnabled,
              onChanged: (v) {
                _settings.codexEnabled = v;
                _saveSettings();
              },
            ),
            settingDivider,
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Danbooru 中英对照表', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 3),
              Text(
                _dictStatus ??
                    (DictManager.instance.downloaded
                        ? '完整版已下载 · ${DictManager.instance.count} 条标签${DictManager.instance.downloadedAt != null ? ' · ${DictManager.instance.downloadedAt!.month}/${DictManager.instance.downloadedAt!.day} 更新' : ''}'
                        : '内置精简词库可用；完整版约 25MB、34 万+ 标签、每日更新'),
                style: const TextStyle(fontSize: 12, height: 1.4, color: kGray),
              ),
              const SizedBox(height: 10),
              if (_dictProgress != null) ...[
                LinearProgressIndicator(
                  value: _dictProgress,
                  minHeight: 6,
                  backgroundColor: kCard,
                  color: kBlue,
                  borderRadius: BorderRadius.circular(3),
                ),
                const SizedBox(height: 8),
                Text('下载中 ${(_dictProgress! * 100).toStringAsFixed(0)}%',
                    style: const TextStyle(
                        fontSize: 11,
                        color: kGray,
                        fontFeatures: [FontFeature.tabularFigures()])),
                const SizedBox(height: 8),
              ],
              Row(children: [
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _dictProgress != null ? null : _downloadDict,
                    child: Text(
                        DictManager.instance.downloaded ? '重新下载完整版' : '下载完整版'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _dictProgress != null ? null : _checkDictUpdate,
                  child: const Text('检查更新'),
                ),
              ]),
            ])),
            settingDivider,
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('amenorira 中文标签库', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 3),
              Text(
                _ameStatus ??
                    (AmenoriraManager.instance.downloaded
                        ? '已下载 · ${AmenoriraManager.instance.count} 条标签${AmenoriraManager.instance.downloadedAt != null ? ' · ${AmenoriraManager.instance.downloadedAt!.month}/${AmenoriraManager.instance.downloadedAt!.day} 更新' : ''} · 含别名与注释，离线可用'
                        : '约 10MB、10 万+ 标签，中文译名详细，含中日英别名与一句注释；对照表条数更多（34 万+）但只有译名'),
                style: const TextStyle(fontSize: 12, height: 1.4, color: kGray),
              ),
              const SizedBox(height: 10),
              if (_ameProgress != null) ...[
                LinearProgressIndicator(
                  value: _ameProgress,
                  minHeight: 6,
                  backgroundColor: kCard,
                  color: kBlue,
                  borderRadius: BorderRadius.circular(3),
                ),
                const SizedBox(height: 8),
                Text(
                    _ameProgress! < 0.8
                        ? '下载中 ${(_ameProgress! * 100).toStringAsFixed(0)}%'
                        : '解析入库中…',
                    style: const TextStyle(
                        fontSize: 11,
                        color: kGray,
                        fontFeatures: [FontFeature.tabularFigures()])),
                const SizedBox(height: 8),
              ],
              Row(children: [
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _ameProgress != null ? null : _downloadAme,
                    child: Text(AmenoriraManager.instance.downloaded
                        ? '重新下载更新'
                        : '下载标签库'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _ameProgress != null ? null : _checkAmeUpdate,
                  child: const Text('检查更新'),
                ),
              ]),
              const SizedBox(height: 14),
              const Text('补全词库来源', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 3),
              const Text('合并时同名标签优先 amenorira（译名/注释更全）；未下载的来源自动跳过',
                  style: TextStyle(fontSize: 12, height: 1.4, color: kGray)),
              const SizedBox(height: 8),
              DragSegmented<String>(
                items: const [
                  ('ffdkj', '对照表'),
                  ('amenorira', 'amenorira'),
                  ('both', '合并'),
                ],
                selected: _settings.dictSource,
                onChanged: (v) {
                  _settings.dictSource = v;
                  _saveSettings();
                  setState(() {});
                },
              ),
            ])),
            settingDivider,
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('拼音数据（pinyin-data）', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 3),
              Text(
                _pyStatus ??
                    (PinyinDataManager.instance.downloaded
                        ? '已下载 · ${PinyinDataManager.instance.count} 字${PinyinDataManager.instance.version.isNotEmpty ? ' · 版本 ${PinyinDataManager.instance.version}' : ''}${PinyinDataManager.instance.downloadedAt != null ? ' · ${PinyinDataManager.instance.downloadedAt!.month}/${PinyinDataManager.instance.downloadedAt!.day} 更新' : ''} · 多音字/生僻字全读音，补全全拼与首字母离线可用'
                        : '约 1MB、4 万+ 汉字含多音字全部读音；下载后标签库中文译名可按拼音全拼/首字母补全（提示词与灵感图库搜索）'),
                style: const TextStyle(fontSize: 12, height: 1.4, color: kGray),
              ),
              const SizedBox(height: 10),
              if (_pyProgress != null) ...[
                LinearProgressIndicator(
                  value: _pyProgress,
                  minHeight: 6,
                  backgroundColor: kCard,
                  color: kBlue,
                  borderRadius: BorderRadius.circular(3),
                ),
                const SizedBox(height: 8),
                Text(
                    _pyProgress! < 0.8
                        ? '下载中 ${(_pyProgress! * 100).toStringAsFixed(0)}%'
                        : '解析中…',
                    style: const TextStyle(
                        fontSize: 11,
                        color: kGray,
                        fontFeatures: [FontFeature.tabularFigures()])),
                const SizedBox(height: 8),
              ],
              Row(children: [
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _pyProgress != null ? null : _downloadPinyin,
                    child: Text(PinyinDataManager.instance.downloaded
                        ? '重新下载更新'
                        : '下载拼音数据'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _pyProgress != null ? null : _checkPinyinUpdate,
                  child: const Text('检查更新'),
                ),
              ]),
            ])),
            settingDivider,
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('ECDICT 英汉词典（替补）', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 3),
              Text(
                _ecStatus ??
                    (EcdictManager.instance.downloaded
                        ? '已下载 · ${EcdictManager.instance.count} 条词条${EcdictManager.instance.downloadedAt != null ? ' · ${EcdictManager.instance.downloadedAt!.month}/${EcdictManager.instance.downloadedAt!.day} 更新' : ''} · 离线可用'
                        : '约 66MB 下载、入库约 40 万词条；标签无中文译名时替补释义（不覆盖标签库译名），补全可中文反查英文词，长按补全行/详情标签看释义'),
                style: const TextStyle(fontSize: 12, height: 1.4, color: kGray),
              ),
              const SizedBox(height: 10),
              if (_ecProgress != null) ...[
                LinearProgressIndicator(
                  value: _ecProgress,
                  minHeight: 6,
                  backgroundColor: kCard,
                  color: kBlue,
                  borderRadius: BorderRadius.circular(3),
                ),
                const SizedBox(height: 8),
                Text(
                    _ecProgress! < 0.65
                        ? '下载中 ${(_ecProgress! * 100).toStringAsFixed(0)}%'
                        : _ecProgress! < 0.85
                            ? '解析词典中…'
                            : '入库中…',
                    style: const TextStyle(
                        fontSize: 11,
                        color: kGray,
                        fontFeatures: [FontFeature.tabularFigures()])),
                const SizedBox(height: 8),
              ],
              Row(children: [
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _ecProgress != null ? null : _downloadEcdict,
                    child: Text(
                        EcdictManager.instance.downloaded ? '重新下载更新' : '下载词典'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _ecProgress != null ? null : _checkEcdictUpdate,
                  child: const Text('检查更新'),
                ),
              ]),
            ])),
            settingDivider,
            SettingSwitchRow(
              title: '词库自动更新',
              value: _settings.autoUpdateDict,
              onChanged: (v) {
                _settings.autoUpdateDict = v;
                _saveSettings();
              },
            ),
            settingDivider,
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('NovelAI 法典（自行下载导入）', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 3),
              Text(
                  _codexStatus ??
                      (CodexManager.instance.count > 0
                          ? '已导入 ${CodexManager.instance.count} 条词条，补全与预设可搜，带「法典」标'
                          : '词条与数据汇编有版权限制，本应用不内置、不打包分发；请自行下载数据包后在此导入'),
                  style:
                      const TextStyle(fontSize: 12, height: 1.4, color: kGray)),
              const SizedBox(height: 10),
              _accountField(_codexUrl, '法典数据包 URL（JSON）',
                  hint: '粘贴你自行下载的数据包直链'),
              Row(children: [
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _codexBusy ? null : _importCodexUrl,
                    child: const Text('从 URL 导入'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _codexBusy ? null : _importCodexFile,
                  child: const Text('选本地 JSON'),
                ),
                if (CodexManager.instance.count > 0) ...[
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () async {
                      await CodexManager.instance.clear();
                      if (mounted) {
                        setState(() => _codexStatus = '法典词条已清除');
                      }
                    },
                    child: const Text('清除'),
                  ),
                ],
              ]),
            ])),
          ]),
          _section('灵感图库',
              innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              children: [
                Row(children: [
                  const Icon(Icons.explore_outlined, color: kBlue, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('账户登录与管理在灵感图库右上角头像',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w500)),
                  ),
                ]),
                const SizedBox(height: 8),
                Text(
                    'Danbooru ${_danSaved ? '已登录' : '未登录'} · Gelbooru ${_gelSaved ? '已登录' : '未登录'}。点头像可登录、同步收藏、退出；API Key 只存本机安全存储。',
                    style: const TextStyle(
                        fontSize: 12, height: 1.5, color: kGray)),
                const SizedBox(height: 14),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('默认来源', style: TextStyle(fontSize: 15)),
                ),
                const SizedBox(height: 8),
                DragSegmented<String>(
                  items: const [
                    ('danbooru', 'Danbooru'),
                    ('gelbooru', 'Gelbooru'),
                  ],
                  selected: _settings.exploreSource,
                  onChanged: (v) {
                    _settings.exploreSource = v;
                    _saveSettings();
                    setState(() {});
                  },
                ),
                const SizedBox(height: 14),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('默认分级', style: TextStyle(fontSize: 15)),
                ),
                const SizedBox(height: 8),
                DragSegmented<String>(
                  items: const [
                    ('all', '全部'),
                    ('g', '安全'),
                    ('s', '敏感'),
                    ('q', '擦边'),
                    ('e', '露骨'),
                  ],
                  selected: _settings.exploreRating,
                  onChanged: (v) {
                    _settings.exploreRating = v;
                    _saveSettings();
                    setState(() {});
                  },
                ),
              ]),
          _section('日志',
              innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading:
                      const Icon(Icons.receipt_long_outlined, color: kBlue),
                  title:
                      const Text('查看 / 导出日志', style: TextStyle(fontSize: 15)),
                  subtitle: const Text('记录账户查询、生成与错误，可导出发给开发者修复；不含 Token 原文',
                      style: TextStyle(fontSize: 12, color: kGray)),
                  trailing: const Icon(Icons.chevron_right, color: kGray),
                  onTap: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const LogPage())),
                ),
              ]),
          _section('版本更新',
              innerPadding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
              children: [
                SettingSwitchRow(
                  title: '启动时自动检查更新',
                  subtitle: '有新版弹窗提示；点忽略此版本才不再提示该版',
                  value: _settings.autoCheckUpdate,
                  onChanged: (v) {
                    _settings.autoCheckUpdate = v;
                    _saveSettings();
                    setState(() {});
                  },
                ),
                settingDivider,
                SettingSwitchRow(
                  title: '获取预览版更新',
                  subtitle: '默认开启：接收预览版（prerelease）；关闭只接收正式版',
                  value: _settings.previewUpdate,
                  onChanged: (v) {
                    _settings.previewUpdate = v;
                    _saveSettings();
                    setState(() {});
                  },
                ),
                settingDivider,
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.system_update_outlined,
                      color: kBlue),
                  title: const Text('检查更新', style: TextStyle(fontSize: 15)),
                  subtitle: const Text('当前 v$kAppVersion · 从 GitHub Release 下载安装',
                      style: TextStyle(fontSize: 12, color: kGray)),
                  trailing: const Icon(Icons.chevron_right, color: kGray),
                  onTap: _manualCheckUpdate,
                ),
              ]),
          _section('关于',
              innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              children: [
                if (_settings.showMascot) ...[
                  const MascotAboutCard(),
                  const SizedBox(height: 16),
                ],
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('水苍玉 v$kAppVersion'),
                  subtitle: Text(
                      '仓库：github.com/whjwwo/novelai-client\n数据源致谢：ffdkj Danbooru 中英对照表（MIT）、amenorira danbooru-tags-data-zh 中文标签库、mozillazg pinyin-data 拼音数据、skywind3000 ECDICT 英汉词典、AgIzT NovelAI-Tag 法典（用户自行下载）、Danbooru、Gelbooru'),
                ),
              ]),
        ],
      ),
    );
  }
}

class GalleryPage extends StatefulWidget {
  final List<GenImage> images;
  final VoidCallback onChanged;
  final void Function(GenImage img) onReuse;
  final void Function(GenImage img) onRegenerate;
  final void Function(GenImage img) onImg2Img;
  final void Function(GenImage img) onUpscale;
  final void Function(GenImage img) onInpaint;
  final Future<bool> Function() onImport;
  final VoidCallback? onClose; // 保活模式关闭=隐藏不销毁
  final bool artistTestMode; // 画师测试开启时显示「画师」分页
  final int testedArtistCount; // 已测试画师数量
  const GalleryPage({
    super.key,
    required this.images,
    required this.onChanged,
    required this.onReuse,
    required this.onRegenerate,
    required this.onImg2Img,
    required this.onUpscale,
    required this.onInpaint,
    required this.onImport,
    this.onClose,
    this.artistTestMode = false,
    this.testedArtistCount = 0,
  });
  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  int _tab = 0; // 0 全部 1 收藏 2 超分 3 画师（画师测试开启时）
  String _query = '';
  String _modelFilter = '全部模型'; // 存模型 id 或「全部模型」
  String _ratioFilter = '全部比例';
  bool _newestFirst = true;
  bool _selecting = false;
  final Set<String> _selected = {};
  final ScrollController _scroll = ScrollController();
  final FocusNode _searchFocus = FocusNode();
  // 头部折叠走 ValueNotifier 局部刷新，滚动时不重建瀑布流
  final ValueNotifier<bool> _headerCollapsedN = ValueNotifier(false);
  bool get _headerCollapsed => _headerCollapsedN.value;
  set _headerCollapsed(bool v) => _headerCollapsedN.value = v;
  double _lastOffset = 0;
  // 分页渲染：进页只构建首屏附近卡片，滚近底部再扩，避免全量解码长帧
  int _renderCount = 36;
  List<GenImage>? _filteredCache;
  String _filteredKey = '';

  bool get _filterActive =>
      _query.isNotEmpty ||
      _modelFilter != '全部模型' ||
      _ratioFilter != '全部比例' ||
      !_newestFirst;

  int get _favCount => widget.images.where((e) => e.favorite).length;
  int get _srCount => widget.images.where((e) => e.kind == '超分').length;
  // 画师分页：画师测试期间收藏的画师作品（提示词含 artist: 且已收藏）
  bool _isArtistWork(GenImage e) =>
      e.favorite && e.prompt.toLowerCase().contains('artist:');
  int get _artistCount => widget.images.where(_isArtistWork).length;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _searchFocus.addListener(() {
      if (_searchFocus.hasFocus && _headerCollapsed) {
        _headerCollapsed = false;
      }
    });
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final offset = _scroll.offset;
    // 滚近底部扩一页渲染（提前 1200px 预扩，滚动不露白）
    final pos = _scroll.position;
    if (pos.maxScrollExtent - offset < 1200 &&
        _renderCount < _filtered.length) {
      setState(() => _renderCount += 36);
    }
    final delta = offset - _lastOffset;
    _lastOffset = offset;
    if (_selecting || _searchFocus.hasFocus) return;
    if (offset < 24 && _headerCollapsed) {
      _headerCollapsed = false;
    } else if (offset > 80 && delta > 6 && !_headerCollapsed) {
      _headerCollapsed = true;
    } else if (delta < -6 && _headerCollapsed) {
      _headerCollapsed = false;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _searchFocus.dispose();
    _headerCollapsedN.dispose();
    super.dispose();
  }

  List<GenImage> get _filtered {
    // 过滤+排序结果缓存：滚动/头部折叠等重建不再全量重算
    final key =
        '$_tab|$_query|$_modelFilter|$_ratioFilter|$_newestFirst|${widget.images.length}|$_favCount|$_srCount|${widget.images.isEmpty ? '' : widget.images.last.path}';
    final cached = _filteredCache;
    if (cached != null && _filteredKey == key) return cached;
    var list = widget.images.reversed.toList();
    if (_tab == 1) list = list.where((e) => e.favorite).toList();
    if (_tab == 2) list = list.where((e) => e.kind == '超分').toList();
    if (_tab == 3) list = list.where(_isArtistWork).toList();
    if (_query.isNotEmpty) {
      list = list
          .where((e) =>
              e.prompt.toLowerCase().contains(_query.toLowerCase()) ||
              '${e.seed}'.contains(_query))
          .toList();
    }
    if (_modelFilter != '全部模型') {
      list = list.where((e) => e.model == _modelFilter).toList();
    }
    if (_ratioFilter != '全部比例') {
      list = list.where((e) => e.ratioLabel == _ratioFilter).toList();
    }
    list.sort((a, b) => _newestFirst
        ? b.createdAt.compareTo(a.createdAt)
        : a.createdAt.compareTo(b.createdAt));
    _filteredCache = list;
    _filteredKey = key;
    return list;
  }

  Widget _galleryMasonry(List<GenImage> list) {
    final shown =
        list.length > _renderCount ? list.sublist(0, _renderCount) : list;
    final cols = <List<GenImage>>[[], []];
    final heights = [0.0, 0.0];
    for (final img in shown) {
      final aspect = img.height == 0 ? 0.75 : img.width / img.height;
      final i = heights[0] <= heights[1] ? 0 : 1;
      cols[i].add(img);
      heights[i] += 1 / aspect.clamp(0.45, 1.8);
    }
    return SingleChildScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 22),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: _galleryColumn(cols[0])),
        const SizedBox(width: 10),
        Expanded(child: _galleryColumn(cols[1])),
      ]),
    );
  }

  Widget _galleryColumn(List<GenImage> images) {
    return Column(children: [
      for (final img in images)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: RepaintBoundary(child: _galleryCard(img)),
        ),
    ]);
  }

  Widget _galleryCard(GenImage img) {
    final selected = _selected.contains(img.path);
    final aspect =
        (img.height == 0 ? 0.75 : img.width / img.height).clamp(0.45, 1.8);
    return GestureDetector(
      onTap: () {
        if (_selecting) {
          setState(() =>
              selected ? _selected.remove(img.path) : _selected.add(img.path));
        } else {
          _openDetail(img);
        }
      },
      onLongPress: () => setState(() {
        _selecting = true;
        _selected.add(img.path);
      }),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: (_selecting && selected)
              ? Border.all(color: kBlue, width: 2.5)
              : null,
          boxShadow: const [
            BoxShadow(
                color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1)),
            BoxShadow(
                color: Color(0x14000000), blurRadius: 22, offset: Offset(0, 8)),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: AspectRatio(
            aspectRatio: aspect,
            child: Stack(children: [
              Positioned.fill(
                child: Image.file(File(img.path),
                    fit: BoxFit.cover, cacheWidth: 420, gaplessPlayback: true),
              ),
              // 左下比例尺寸胶囊（原型）+ 功能角标叠在其上
              Positioned(
                left: 8,
                bottom: 8,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (img.kind != '文生图' || img.refCount > 0) ...[
                      _cardBadge(
                          [
                            if (img.kind == '超分')
                              '超分 ${img.scaleLabel}${img.stripped ? ' · 已擦除' : ''}'
                            else if (img.kind != '文生图')
                              img.kind,
                            if (img.refCount > 0) '参考 ×${img.refCount}',
                          ].join(' · '),
                          blue: true),
                      const SizedBox(height: 5),
                    ],
                    _cardBadge(
                        '${img.ratioLabel} · ${img.width}×${img.height}'),
                  ],
                ),
              ),
              if (_selecting)
                Positioned(
                  top: 8,
                  left: 8,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: selected ? kBlue : Colors.white.withOpacity(0.85),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.check,
                        size: 16, color: selected ? Colors.white : kGray),
                  ),
                ),
              Positioned(
                top: 8,
                right: 8,
                child: GestureDetector(
                  onTap: () {
                    setState(() => img.favorite = !img.favorite);
                    widget.onChanged();
                  },
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.85),
                      shape: BoxShape.circle,
                      boxShadow: AppShadow.sm,
                    ),
                    child: Icon(
                      img.favorite ? Icons.favorite : Icons.favorite_border,
                      size: 19,
                      color: img.favorite ? kBlue : kGray,
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _cardBadge(String text, {bool blue = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.85),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: blue ? kBlue : kGray),
      ),
    );
  }

  /// 原型三枚下拉胶囊：白底、圆角 99、右侧 chevron；选中非默认时蓝 tint+蓝描边。
  Widget _filterPill(String label, bool active, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 38,
          decoration: BoxDecoration(
            color: active ? kBlue.withOpacity(0.10) : Colors.white,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
                color: active ? kBlue.withOpacity(0.35) : AppColors.line),
            boxShadow: AppShadow.sm,
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Flexible(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? kBlue : kInk)),
            ),
            const SizedBox(width: 2),
            Icon(Icons.expand_more, size: 17, color: active ? kBlue : kGray),
          ]),
        ),
      ),
    );
  }

  Future<void> _pickFilter({
    required String title,
    required List<(String, String)> options, // (value, label)
    required String current,
    required void Function(String) onPick,
  }) async {
    final picked = await showFrostedPanel<String>(
      context,
      maxHeightFactor: 0.6,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 8),
            for (final (value, label) in options)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(label,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: value == current
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: value == current ? kBlue : kInk)),
                trailing: value == current
                    ? const Icon(Icons.check, color: kBlue, size: 20)
                    : null,
                onTap: () => Navigator.pop(context, value),
              ),
          ]),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => onPick(picked));
  }

  String get _modelLabel => _modelFilter == '全部模型'
      ? '全部模型'
      : kModels
          .firstWhere((m) => m.id == _modelFilter,
              orElse: () => ModelOption(_modelFilter, _modelFilter))
          .label;

  Widget _emptyState() {
    final totallyEmpty = widget.images.isEmpty;
    final (icon, text) = totallyEmpty
        ? (Icons.photo_library_outlined, '还没有图片，去生成第一张吧')
        : _tab == 3
            ? (Icons.palette_outlined,
                '还没有收藏的画师作品\n画师测试生成的图点爱心收藏后会单独放这里\n已测试画师 ${widget.testedArtistCount} 位')
            : _tab == 2
            ? (Icons.zoom_in, '还没有超分图片\n在详情或功能列表里对图片超分')
            : _tab == 1
                ? (Icons.favorite_border, '还没有收藏\n长按主页图片或点卡片爱心收藏')
                : (Icons.search_off, '没有符合筛选的图片');
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (totallyEmpty)
            Image.asset('assets/mascot/full.webp',
                height: 280, fit: BoxFit.contain, cacheHeight: 840)
          else
            Image.asset('assets/mascot/chibi_idle.webp',
                height: 150, fit: BoxFit.contain, cacheHeight: 450),
          const SizedBox(height: 8),
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(
                color: AppColors.fill, shape: BoxShape.circle),
            child: Icon(icon, size: 32, color: kGray),
          ),
          const SizedBox(height: 16),
          Text(text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: kGray, height: 1.6, fontSize: 14)),
          const SizedBox(height: 20),
          if (totallyEmpty) ...[
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: kBlue,
                  minimumSize: const Size(168, 48),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(99))),
              onPressed: () => Navigator.pop(context),
              child: const Text('去生成'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size(168, 48),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(99)),
                  side: BorderSide(color: kBlue.withOpacity(0.4))),
              onPressed: () async {
                final ok = await widget.onImport();
                if (ok && mounted) setState(() => _tab = 0);
              },
              icon: const Icon(Icons.add_photo_alternate_outlined,
                  size: 18, color: kBlue),
              label: const Text('导入图片', style: TextStyle(color: kBlue)),
            ),
          ] else if (_filterActive)
            TextButton(
              onPressed: () => setState(() {
                _query = '';
                _modelFilter = '全部模型';
                _ratioFilter = '全部比例';
                _newestFirst = true;
              }),
              child: const Text('清除筛选', style: TextStyle(color: kBlue)),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final totallyEmpty = widget.images.isEmpty;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          // 原型头部：大标题 + 计数副标题，右侧选择 + 关闭圆钮
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_selecting ? '已选 ${_selected.length} 张' : '画廊',
                          style: const TextStyle(
                              fontSize: 28,
                              height: 1.15,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.56)),
                      const SizedBox(height: 5),
                      Text(
                          '共 ${widget.images.length} 张 · 已收藏 $_favCount 张 · 超分 $_srCount 张${widget.artistTestMode ? ' · 已测画师 ${widget.testedArtistCount} 位' : ''}',
                          style: const TextStyle(fontSize: 13, color: kGray)),
                    ]),
              ),
              TextButton(
                onPressed: totallyEmpty
                    ? null
                    : () => setState(() {
                          _selecting = !_selecting;
                          if (!_selecting) _selected.clear();
                        }),
                child: Text(_selecting ? '取消' : '选择',
                    style: TextStyle(
                        color: totallyEmpty ? kGray.withOpacity(0.5) : kBlue,
                        fontSize: 15,
                        fontWeight: FontWeight.w600)),
              ),
              GestureDetector(
                onTap: () {
                  if (widget.onClose != null) {
                    widget.onClose!();
                  } else {
                    Navigator.pop(context);
                  }
                },
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: const BoxDecoration(
                      color: AppColors.fill, shape: BoxShape.circle),
                  child: const Icon(Icons.close, size: 19, color: kGray),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(
                child: DragSegmented<int>(
                  items: [
                    (0, '全部 ${widget.images.length}'),
                    (1, '收藏 $_favCount'),
                    (2, '超分 $_srCount'),
                    if (widget.artistTestMode) (3, '画师 $_artistCount'),
                  ],
                  selected: _tab,
                  onChanged: (v) => setState(() {
                    _tab = v;
                    _renderCount = 36;
                  }),
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _headerCollapsedN,
                builder: (c, collapsed, _) =>
                    (collapsed && !totallyEmpty)
                        ? Stack(children: [
                  IconButton(
                    tooltip: '展开搜索与筛选',
                    onPressed: () => _headerCollapsed = false,
                    icon:
                        Icon(Icons.tune, color: _filterActive ? kBlue : kGray),
                  ),
                  if (_filterActive)
                    Positioned(
                      right: 10,
                      top: 10,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                            color: kBlue, shape: BoxShape.circle),
                      ),
                    ),
                          ])
                        : const SizedBox.shrink(),
              ),
            ]),
          ),
          // 空画廊时搜索/筛选收起不占位（截图对照）
          ValueListenableBuilder<bool>(
            valueListenable: _headerCollapsedN,
            builder: (c, collapsed, _) => AnimatedSize(
            duration: const Duration(milliseconds: 290),
            curve: AppMotion.ease,
            alignment: Alignment.topCenter,
            child: (totallyEmpty || (collapsed && !_selecting))
                ? const SizedBox(width: double.infinity, height: 6)
                : Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                      child: TextField(
                        focusNode: _searchFocus,
                        decoration: InputDecoration(
                          hintText: '搜索提示词或种子',
                          prefixIcon: const Icon(Icons.search, color: kGray),
                          filled: true,
                          fillColor: AppColors.fill,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 12),
                          constraints:
                              const BoxConstraints.tightFor(height: 40),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                          isDense: true,
                        ),
                        onChanged: (v) => setState(() {
                          _query = v.trim();
                          _renderCount = 36;
                        }),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(children: [
                        _filterPill(_modelLabel, _modelFilter != '全部模型', () {
                          _pickFilter(
                            title: '模型',
                            options: [
                              ('全部模型', '全部模型'),
                              for (final m in kModels) (m.id, m.label),
                            ],
                            current: _modelFilter,
                            onPick: (v) => _modelFilter = v,
                          );
                        }),
                        const SizedBox(width: 8),
                        _filterPill(_ratioFilter, _ratioFilter != '全部比例', () {
                          _pickFilter(
                            title: '比例',
                            options: const [
                              ('全部比例', '全部比例'),
                              ('竖', '竖图'),
                              ('方', '方图'),
                              ('横', '横图'),
                              ('长', '长图'),
                            ],
                            current: _ratioFilter,
                            onPick: (v) => _ratioFilter = v,
                          );
                        }),
                        const SizedBox(width: 8),
                        _filterPill(
                            _newestFirst ? '最新优先' : '最旧优先', !_newestFirst, () {
                          _pickFilter(
                            title: '排序',
                            options: const [
                              ('new', '最新优先'),
                              ('old', '最旧优先'),
                            ],
                            current: _newestFirst ? 'new' : 'old',
                            onPick: (v) => _newestFirst = v == 'new',
                          );
                        }),
                      ]),
                    ),
                  ]),
            ),
          ),
          Expanded(
            child: list.isEmpty ? _emptyState() : _galleryMasonry(list),
          ),
        ]),
      ),
      bottomNavigationBar: _selecting
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: Row(children: [
                  TextButton(
                    onPressed: () => setState(() {
                      if (_selected.length == list.length) {
                        _selected.clear();
                      } else {
                        _selected
                          ..clear()
                          ..addAll(list.map((e) => e.path));
                      }
                    }),
                    child: Text(
                        _selected.length == list.length && list.isNotEmpty
                            ? '全不选'
                            : '全选'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () {
                            for (final e in widget.images) {
                              if (_selected.contains(e.path)) e.favorite = true;
                            }
                            widget.onChanged();
                            setState(() {});
                          },
                    child: const Text('收藏'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final paths = _selected
                                .where((path) => File(path).existsSync())
                                .toList();
                            final ok = await SaveExport.saveAllToGallery(paths,
                                format: SettingsStore
                                    .instance.settings.exportFormat,
                                quality: SettingsStore
                                    .instance.settings.exportQuality);
                            if (mounted) {
                              showTopToast(context, '已保存 $ok 张到相册');
                            }
                          },
                    child: const Text('保存'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final paths = _selected
                                .where((path) => File(path).existsSync())
                                .toList();
                            try {
                              final done = await SaveExport.exportZip(
                                  paths, 'novelai_${paths.length}张.zip',
                                  format: SettingsStore
                                      .instance.settings.exportFormat,
                                  quality: SettingsStore
                                      .instance.settings.exportQuality);
                              if (mounted && done) {
                                showTopToast(context, '已导出 zip');
                              }
                            } catch (e) {
                              if (mounted) {
                                showTopToast(context, '导出失败：$e');
                              }
                            }
                          },
                    child: const Text('导出'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final files = _selected
                                .where((path) => File(path).existsSync())
                                .map((path) => XFile(path))
                                .toList();
                            if (files.isNotEmpty) {
                              await SharePlus.instance.share(ShareParams(
                                  files: files, text: '水苍玉图片'));
                            }
                          },
                    child: const Text('分享'),
                  ),
                  TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: Text('删除选中的 ${_selected.length} 张？'),
                                actions: [
                                  TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: const Text('取消')),
                                  FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      child: const Text('删除')),
                                ],
                              ),
                            );
                            if (ok == true) {
                              widget.images.removeWhere((e) {
                                if (!_selected.contains(e.path)) return false;
                                try {
                                  File(e.path).deleteSync();
                                } catch (_) {}
                                return true;
                              });
                              _selected.clear();
                              _selecting = false;
                              widget.onChanged();
                              if (mounted) setState(() {});
                            }
                          },
                    child: const Text('删除',
                        style: TextStyle(color: AppColors.red)),
                  ),
                ]),
              ),
            )
          : null,
    );
  }

  void _openDetail(GenImage img) {
    final list = _filtered;
    final index = list.indexOf(img);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ImageDetailPage(
          images: list,
          initialIndex: index < 0 ? 0 : index,
          onChanged: () {
            widget.onChanged();
            if (mounted) setState(() {});
          },
          onReuse: (im) {
            Navigator.pop(context); // 关详情（画廊保活层由回调隐藏）
            widget.onReuse(im);
          },
          onRegenerate: (im) {
            Navigator.pop(context);
            widget.onRegenerate(im);
          },
          onImg2Img: (im) {
            Navigator.pop(context);
            widget.onImg2Img(im);
          },
          onUpscale: (im) => widget.onUpscale(im),
          onInpaint: (im) => widget.onInpaint(im),
          onDelete: (im) {
            widget.images.remove(im);
            try {
              File(im.path).deleteSync();
            } catch (_) {}
            widget.onChanged();
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }
}

class ImageDetailPage extends StatefulWidget {
  final List<GenImage> images;
  final int initialIndex;
  final VoidCallback onChanged;
  final void Function(GenImage img) onReuse;
  final void Function(GenImage img) onRegenerate;
  final void Function(GenImage img) onImg2Img;
  final void Function(GenImage img) onUpscale;
  final void Function(GenImage img) onInpaint;
  final void Function(GenImage img) onDelete;
  const ImageDetailPage({
    super.key,
    required this.images,
    required this.initialIndex,
    required this.onChanged,
    required this.onReuse,
    required this.onRegenerate,
    required this.onImg2Img,
    required this.onUpscale,
    required this.onInpaint,
    required this.onDelete,
  });
  @override
  State<ImageDetailPage> createState() => _ImageDetailPageState();
}

class _ImageDetailPageState extends State<ImageDetailPage> {
  late int _index = widget.initialIndex;
  late final PageController _page =
      PageController(initialPage: widget.initialIndex);
  bool _expanded = false;

  GenImage get img => widget.images[_index.clamp(0, widget.images.length - 1)];

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  String _dateText(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.month}月${d.day}日 ${two(d.hour)}:${two(d.minute)}';
  }

  Widget _action(IconData icon, String label, VoidCallback? onTap,
      {bool active = false}) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon,
              size: 23,
              color: onTap == null
                  ? kGray.withOpacity(0.4)
                  : active
                      ? kBlue
                      : kInk),
          const SizedBox(height: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: onTap == null
                      ? kGray.withOpacity(0.4)
                      : active
                          ? kBlue
                          : kInk)),
        ]),
      ),
    );
  }

  void _openCompare(GenImage im) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ComparePage(
          originalPath: im.sourcePath,
          upscaledPath: im.path,
          scaleLabel: im.scaleLabel.isEmpty ? '' : im.scaleLabel,
          aspectRatio: im.height > 0 ? (im.width / im.height) : 832 / 1216,
          onSave: () async {
            try {
              await SaveExport.saveToGallery(im.path,
                  format: SettingsStore.instance.settings.exportFormat,
                  quality: SettingsStore.instance.settings.exportQuality);
              if (mounted) showTopToast(context, '已保存到相册');
            } catch (e) {
              if (mounted) showTopToast(context, '保存失败：$e');
            }
          },
          onExport: () async {
            try {
              final done = await SaveExport.exportFile(im.path,
                  format: SettingsStore.instance.settings.exportFormat,
                  quality: SettingsStore.instance.settings.exportQuality);
              if (mounted && done) showTopToast(context, '已导出');
            } catch (e) {
              if (mounted) showTopToast(context, '导出失败：$e');
            }
          },
        ),
      ),
    );
  }

  Future<void> _moreMenu() async {
    final im = img;
    await showFrostedPanel<void>(
      context,
      maxHeightFactor: 0.55,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.copy_outlined, color: kBlue),
              title: const Text('复制提示词'),
              onTap: () {
                Navigator.pop(context);
                Clipboard.setData(ClipboardData(text: im.prompt));
                showTopToast(this.context, '提示词已复制');
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.casino_outlined, color: kBlue),
              title: const Text('复制种子'),
              onTap: () {
                Navigator.pop(context);
                Clipboard.setData(ClipboardData(text: '${im.seed}'));
                showTopToast(this.context, '种子已复制');
              },
            ),
            if (im.kind == '超分' && im.sourcePath.isNotEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.compare, color: kBlue),
                title: const Text('对比原图'),
                subtitle: Text('原图 / 超分 ${im.scaleLabel} 拖线对比'),
                onTap: () {
                  Navigator.pop(context);
                  _openCompare(im);
                },
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.ios_share_outlined, color: kBlue),
              title: const Text('分享'),
              onTap: () async {
                Navigator.pop(context);
                await SharePlus.instance.share(ShareParams(
                    files: [XFile(im.path)], text: '水苍玉图片'));
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.folder_open_outlined, color: kBlue),
              title: const Text('导出到…'),
              subtitle: const Text('在文件管理器选择保存位置'),
              onTap: () async {
                Navigator.pop(context);
                try {
                  final done = await SaveExport.exportFile(im.path,
                      format: SettingsStore.instance.settings.exportFormat,
                      quality: SettingsStore.instance.settings.exportQuality);
                  if (mounted && done) showTopToast(this.context, '已导出');
                } catch (e) {
                  if (mounted) showTopToast(this.context, '导出失败：$e');
                }
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.brush_outlined, color: kBlue),
              title: const Text('局部重绘'),
              onTap: () {
                Navigator.pop(context);
                widget.onInpaint(im);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.delete_outline, color: AppColors.red),
              title: const Text('删除图片', style: TextStyle(color: AppColors.red)),
              onTap: () async {
                Navigator.pop(context);
                final ok = await showDialog<bool>(
                  context: this.context,
                  builder: (context) => AlertDialog(
                    title: const Text('删除这张图片？'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const Text('删除')),
                    ],
                  ),
                );
                if (ok == true && mounted) {
                  widget.onDelete(im);
                  if (widget.images.length <= 1) {
                    Navigator.pop(this.context);
                  } else {
                    setState(() {
                      widget.images.remove(im);
                      _index = _index.clamp(0, widget.images.length - 1);
                    });
                  }
                }
              },
            ),
          ]),
        ),
      ),
    );
  }

  /// 可长按选择的提示词块：长按拖选复制片段，右上角一键复制整段。
  Widget _copyablePrompt(String label, String text,
      {bool collapsed = false, Color labelColor = kGray}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Row(children: [
        Text(label,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w600, color: labelColor)),
        const Spacer(),
        GestureDetector(
          onTap: () {
            Clipboard.setData(ClipboardData(text: text));
            showTopToast(context, '$label已复制');
          },
          behavior: HitTestBehavior.opaque,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: kBlue.withOpacity(0.08),
              borderRadius: BorderRadius.circular(99),
            ),
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.copy_outlined, size: 13, color: kBlue),
              SizedBox(width: 4),
              Text('复制整段',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: kBlue)),
            ]),
          ),
        ),
      ]),
      const SizedBox(height: 4),
      TextSelectionTheme(
        data: TextSelectionThemeData(
          selectionColor: kBlue.withOpacity(0.25),
          cursorColor: kBlue,
          selectionHandleColor: kBlue,
        ),
        child: SelectableText(
          text,
          maxLines: collapsed ? 2 : null,
          style: const TextStyle(
              fontFamily: 'monospace', fontSize: 13, height: 1.55, color: kGray),
        ),
      ),
    ]);
  }

  /// 超分擦除图：回读文件实际元数据展示擦除效果，
  /// 与本地记录的原图提示词区分标注。
  Widget _strippedMetaSection(GenImage im) {
    return FutureBuilder(
      future: MetadataGuard.readDisplay(im.path),
      builder: (context, snap) {
        final data = snap.data;
        final Widget body;
        if (snap.connectionState != ConnectionState.done) {
          body = const Text('正在回读擦除后元数据…',
              style: TextStyle(fontSize: 13, color: kGray));
        } else if (data == null) {
          body = const Text('已擦除 · 无法回读元数据（非 PNG）',
              style: TextStyle(fontSize: 13, color: kGray));
        } else if (!data.hasMeta) {
          body = const Text('已擦除 · 无提示词元数据（正面/负面均已擦净）',
              style: TextStyle(fontSize: 13, color: kGray));
        } else {
          body = Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const Text('擦除后显示（自定义元数据）· 长按可选择复制',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: kBlue)),
                const SizedBox(height: 6),
                if (data.positive.isEmpty)
                  const Text('正面：（空）',
                      style: TextStyle(fontSize: 13, color: kGray))
                else
                  _copyablePrompt('正面', data.positive,
                      collapsed: !_expanded, labelColor: kBlue),
                if (_expanded) ...[
                  const SizedBox(height: 8),
                  if (data.negative.isEmpty)
                    const Text('负面：（空）',
                        style: TextStyle(fontSize: 13, color: kGray))
                  else
                    _copyablePrompt('负面', data.negative, labelColor: kBlue),
                ],
              ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          body,
          const SizedBox(height: 4),
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? '收起' : '展开全文',
                style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600, color: kBlue)),
          ),
          if (_expanded && im.prompt.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('原图提示词（仅本地记录，文件内已擦除）',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: kGray)),
            const SizedBox(height: 6),
            _copyablePrompt('正面', im.prompt),
            if (im.uc.isNotEmpty) ...[
              const SizedBox(height: 8),
              _copyablePrompt('负面', im.uc),
            ],
            if (im.charPrompt.isNotEmpty) ...[
              const SizedBox(height: 8),
              _copyablePrompt('角色', im.charPrompt),
            ],
          ],
        ]);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final im = img;
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          // 原型顶部：返回圆钮 + 居中计数
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(children: [
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.85),
                    shape: BoxShape.circle,
                    boxShadow: AppShadow.sm,
                  ),
                  child: const Icon(Icons.chevron_left, size: 26, color: kInk),
                ),
              ),
              Expanded(
                child: Text('${_index + 1} / ${widget.images.length}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: kGray)),
              ),
              const SizedBox(width: 44),
            ]),
          ),
          Expanded(
            child: Stack(children: [
              PageView.builder(
                controller: _page,
                itemCount: widget.images.length,
                onPageChanged: (i) => setState(() {
                  _index = i;
                  _expanded = false;
                }),
                itemBuilder: (context, i) {
                  final e = widget.images[i];
                  // 按真实宽高比完整显示：横图横排、竖图竖排，不裁切
                  final aspect =
                      e.height > 0 ? e.width / e.height : 832 / 1216;
                  return LayoutBuilder(builder: (c, cons) {
                    final availW = cons.maxWidth - 40;
                    final availH = cons.maxHeight - 24;
                    var w = availW;
                    var h = w / aspect;
                    if (h > availH) {
                      h = availH;
                      w = h * aspect;
                    }
                    return Center(
                      child: Container(
                        width: w,
                        height: h,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: AppShadow.md,
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: Image.file(File(e.path),
                              fit: BoxFit.cover,
                              cacheWidth: 960,
                              gaplessPlayback: true),
                        ),
                      ),
                    );
                  });
                },
              ),
              if (im.kind == '超分' && im.sourcePath.isNotEmpty)
                Positioned(
                  right: 40,
                  bottom: 26,
                  child: GestureDetector(
                    onTap: () => _openCompare(im),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 13, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xE6FFFFFF),
                        borderRadius: BorderRadius.circular(99),
                        boxShadow: AppShadow.md,
                      ),
                      child:
                          const Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.compare, size: 16, color: kBlue),
                        SizedBox(width: 6),
                        Text('对比原图',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: kInk)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
          // 原型底部信息卡
          Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.92),
              borderRadius: BorderRadius.circular(28),
              boxShadow: AppShadow.md,
            ),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(im.displayTitle,
                          style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.4)),
                    ),
                    Text(_dateText(im.createdAt),
                        style: const TextStyle(fontSize: 13, color: kGray)),
                  ]),
                  const SizedBox(height: 8),
                  if (im.kind == '超分' && im.stripped)
                    _strippedMetaSection(im)
                  else if (im.prompt.isNotEmpty) ...[
                    _copyablePrompt('正面提示词 · 长按可选择复制', im.prompt,
                        collapsed: !_expanded),
                    const SizedBox(height: 4),
                    GestureDetector(
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Text(_expanded ? '收起' : '展开全文',
                          style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: kBlue)),
                    ),
                    if (_expanded && im.uc.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _copyablePrompt('负面', im.uc),
                    ],
                    if (_expanded && im.charPrompt.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _copyablePrompt('角色', im.charPrompt),
                    ],
                  ] else
                    const Text('无提示词元数据（外部图片）',
                        style: TextStyle(fontSize: 13, color: kGray)),
                  const SizedBox(height: 8),
                  Text(
                    '${im.modelLabel} · ${im.width}×${im.height} · ${im.steps} 步 · CFG ${im.cfg.toStringAsFixed(1)} · seed ${im.seed}'
                    '${im.kind == '超分' ? ' · 超分 ${im.scaleLabel}${im.stripped ? ' · 已擦除' : ''}' : ''}'
                    '${im.refCount > 0 ? ' · 参考 ×${im.refCount}' : ''}',
                    style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12.5,
                        height: 1.5,
                        color: kGray),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Divider(height: 1, color: AppColors.line),
                  ),
                  Row(children: [
                    _action(
                        im.favorite ? Icons.favorite : Icons.favorite_border,
                        im.favorite ? '已收藏' : '收藏', () {
                      setState(() => im.favorite = !im.favorite);
                      widget.onChanged();
                    }, active: im.favorite),
                    _action(Icons.edit_outlined, '复用',
                        im.kind == '超分' ? null : () => widget.onReuse(im)),
                    _action(Icons.refresh, '再生成',
                        im.kind == '超分' ? null : () => widget.onRegenerate(im)),
                    _action(
                        Icons.open_in_full, '超分', () => widget.onUpscale(im)),
                    _action(Icons.photo_library_outlined, '图生图',
                        () => widget.onImg2Img(im)),
                    _action(Icons.download_outlined, '保存', () async {
                      try {
                        await SaveExport.saveToGallery(im.path,
                            format:
                                SettingsStore.instance.settings.exportFormat,
                            quality:
                                SettingsStore.instance.settings.exportQuality);
                        if (mounted) showTopToast(context, '已保存到相册');
                      } catch (e) {
                        if (mounted) showTopToast(context, '保存失败：$e');
                      }
                    }),
                    _action(Icons.more_horiz, '更多', _moreMenu),
                  ]),
                ]),
          ),
        ]),
      ),
    );
  }
}
