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
import 'ai_assistant.dart';
import 'artist_tray.dart';
import 'background_gen.dart';
import 'base_url_guard.dart';
import 'booru.dart';
import 'ambient.dart';
import 'app_log.dart';
import 'api.dart';
import 'characters.dart';
import 'app_settings.dart';
import 'codex.dart';
import 'presets.dart';
import 'prompt_tools.dart';
import 'drag_select.dart';
import 'index_store.dart';
import 'inpaint.dart';
import 'mascot.dart';
import 'official_presets.dart';
import 'metadata_guard.dart';
import 'upscale.dart';
import 'upscale_logic.dart';
import 'compare.dart';
import 'save_export.dart';
import 'dict.dart';
import 'amenorira.dart';
import 'completion_plus.dart';
import 'ecdict.dart';
import 'pinyin_data.dart';
import 'display_mode.dart';
import 'explore.dart';
import 'gen_logic.dart';
import 'refs.dart';
import 'stats.dart';
import 'tags.dart';
import 'update_check.dart';
import 'thumb_cache.dart';

import 'theme.dart';

part 'settings_page.dart';
part 'gallery_page.dart';
part 'image_detail_page.dart';

Color get kBlue => AppColors.blue;
Color get kBlueDark => AppColors.blueDeep;
Color get kInk => AppColors.ink;
Color get kGray => AppColors.ink2;
Color get kBg => AppColors.bg;
Color get kCard => AppColors.fillSolid;

/// 堆栈截断：保留前 14 行足够定位，又不把日志撑爆。
String _shortStack(StackTrace? stack) {
  if (stack == null) return '(无堆栈)';
  final lines = stack.toString().trim().split('\n');
  return lines.take(14).join('\n');
}

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    // 图片缓存分档（审计 P1-9，注释与数值对齐）：灵感图库瀑布流+详情
    // 大图并存时默认 100MB 易被挤出；按屏幕物理短边分档——
    // ≥1440 给 192MB/384 张，≥1080 给 160MB/320 张，其余 128MB/256 张。
    final view = ui.PlatformDispatcher.instance.views.first;
    final tier = imageCacheTierFor(view.physicalSize.shortestSide);
    PaintingBinding.instance.imageCache.maximumSizeBytes = tier.$1;
    PaintingBinding.instance.imageCache.maximumSize = tier.$2;
    AppLog.appVersion = kAppVersion; // 日志头/UA 版本单源，不再写死
    await AppLog.instance.init();
    ThumbCache.instance.init();
    AppLog.instance.info('启动', '水苍玉 v$kAppVersion 启动');
    AppLog.instance.breadcrumb('启动 v$kAppVersion');
    _startFrameMonitor();
    FlutterError.onError = (details) {
      AppLog.instance.error('异常',
          'FlutterError: ${details.exceptionAsString()}\n${_shortStack(details.stack)}');
      FlutterError.presentError(details);
    };
    // 平台/引擎层异步错误也留堆栈，避免只剩一行无从定位
    ui.PlatformDispatcher.instance.onError = (error, stack) {
      AppLog.instance.error('异常', '平台未捕获异常: $error\n${_shortStack(stack)}');
      return true;
    };
    runApp(const NovelAiApp());
  }, (error, stack) {
    AppLog.instance.error('异常', '未捕获异常: $error\n${_shortStack(stack)}');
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

class NovelAiApp extends StatefulWidget {
  const NovelAiApp({super.key});
  @override
  State<NovelAiApp> createState() => _NovelAiAppState();
}

class _NovelAiAppState extends State<NovelAiApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    themeModeNotifier.addListener(_rebuild);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    themeModeNotifier.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangePlatformBrightness() => _rebuild();

  @override
  Widget build(BuildContext context) {
    final mode = themeModeNotifier.value;
    final brightness = switch (mode) {
      1 => Brightness.light,
      2 => Brightness.dark,
      _ => MediaQuery.platformBrightnessOf(context),
    };
    AppColors.applyBrightness(brightness);
    return MaterialApp(
      title: '水苍玉',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(brightness: brightness),
      // 系统字体放大钳制：跟随放大但封顶 1.35，防胶囊/操作台溢出；
      // 缩小封底 0.9 保可读（字号下限已抬升，见界面审计 P0-2）。
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
              textScaler: mq.textScaler
                  .clamp(minScaleFactor: 0.9, maxScaleFactor: 1.35)),
          child: child!,
        );
      },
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
              child: MascotSplash(onDone: () {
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
  List<CharSlotData> characters;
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
  String? _searchHay;

  /// 画廊搜索 haystack 缓存：4931 张逐键全量 toLowerCase 是搜索卡顿源。
  /// 瘦身（审计 P1-3）：只拼正面提示词+标题+模型+类型+种子，
  /// 负面 uc/角色栏 charPrompt 不再常驻（很少按负面词搜图，
  /// 两者常与正面同长，旧版 4931 张多占约 10–20MB 永不释放）。
  String get searchHay =>
      _searchHay ??= '$prompt\n$title\n$modelLabel\n$kind\n$seed'.toLowerCase();
  GenImage({
    required this.path,
    required this.prompt,
    required this.uc,
    required this.charPrompt,
    this.characters = const [],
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
        'characters': characters.map((e) => e.toJson()).toList(),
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
        path: j['path'] is String ? j['path'] as String : '',
        prompt: j['prompt'] is String ? j['prompt'] as String : '',
        uc: j['uc'] is String ? j['uc'] as String : '',
        charPrompt: j['charPrompt'] is String ? j['charPrompt'] as String : '',
        characters: decodeCharacters(j['characters'],
            j['charPrompt'] is String ? j['charPrompt'] as String : ''),
        seed: (j['seed'] as num?)?.toInt() ?? 0,
        model: j['model'] is String ? j['model'] as String : '',
        width: (j['width'] as num?)?.toInt() ?? 832,
        height: (j['height'] as num?)?.toInt() ?? 1216,
        favorite: j['favorite'] == true,
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        kind: j['kind'] is String ? j['kind'] as String : '文生图',
        refCount: (j['refCount'] as num?)?.toInt() ?? 0,
        sourcePath: j['sourcePath'] is String ? j['sourcePath'] as String : '',
        scaleLabel: j['scaleLabel'] is String ? j['scaleLabel'] as String : '',
        stripped: j['stripped'] == true,
        steps: (j['steps'] as num?)?.toInt() ?? 23,
        cfg: (j['cfg'] as num?)?.toDouble() ?? 5,
        title: j['title'] is String ? j['title'] as String : '',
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
      color: AppColors.frosted,
      borderRadius: BorderRadius.circular(AppRadius.panel),
      border: Border.all(color: AppColors.frostedBorder, width: 0.5),
      shadows: AppShadow.lg,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 6, 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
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
                    Padding(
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
                    style: TextStyle(fontSize: 12, color: AppColors.ink2)),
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
                decoration: BoxDecoration(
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
      color: AppColors.frosted,
      borderRadius: BorderRadius.circular(AppRadius.panel),
      border: Border.all(color: AppColors.frostedBorder, width: 0.5),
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
                    Text('生成分辨率',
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
                      style: TextStyle(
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
                    Padding(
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
                  style: TextStyle(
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
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text('当前图',
                  style: TextStyle(fontSize: 10.5, color: AppColors.ink2)),
            ),
            const SizedBox(width: 5),
          ],
          Text(s.note,
              style: TextStyle(
                  fontSize: 12,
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
                decoration: BoxDecoration(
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
      final accent = isNegative
          ? AppColors.rust
          : isWeight
              ? kBlueDark
              : AppColors.purple;
      final tint = isNegative
          ? AppColors.rust
          : isWeight
              ? AppColors.blue
              : AppColors.purpleSoft;
      // 审计 P0：权重不再是大块蓝底（像系统选中文本）。正文只留极浅底
      // + 下划线，权重数字/括号段加深如徽章；选中态由 selectionColor
      // 的深蓝底区分，一眼分清「权重」与「选中」。
      TextStyle segStyle({bool badge = false}) => TextStyle(
            color: accent,
            fontWeight: FontWeight.w400, // beta.1: 不加粗，字宽不变防折行重排
            backgroundColor: tint.withValues(alpha: badge ? 0.22 : 0.07),
            decoration: TextDecoration.underline,
            decorationColor: tint.withValues(alpha: 0.55),
            decorationThickness: 1.6,
          );
      if (isWeight) {
        final open = seg.indexOf('::') + 2;
        spans.add(TextSpan(
            text: seg.substring(0, open), style: segStyle(badge: true)));
        spans.add(TextSpan(
            text: seg.substring(open, seg.length - 2), style: segStyle()));
        spans.add(TextSpan(text: '::', style: segStyle(badge: true)));
      } else {
        spans.add(
            TextSpan(text: seg.substring(0, 2), style: segStyle(badge: true)));
        spans.add(TextSpan(
            text: seg.substring(2, seg.length - 2), style: segStyle()));
        spans.add(TextSpan(
            text: seg.substring(seg.length - 2), style: segStyle(badge: true)));
      }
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
                  ? AppColors.purpleSoft.withValues(alpha: 0.25)
                  : fixed
                      ? AppColors.pinkSoft.withValues(alpha: 0.22)
                      : null,
              decoration: (slot || fixed) ? TextDecoration.underline : null,
              decorationColor: slot ? AppColors.purpleSoft : AppColors.pinkSoft,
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

class _CharEditor {
  final HighlightController pos;
  final HighlightController neg;
  String name;
  double x;
  double y;
  bool enabled;
  _CharEditor(CharSlotData d)
      : pos = HighlightController(text: d.prompt),
        neg = HighlightController(text: d.uc),
        name = d.name,
        x = d.x,
        y = d.y,
        enabled = d.enabled;
  CharSlotData toData() => CharSlotData(
      name: name, prompt: pos.text, uc: neg.text, x: x, y: y, enabled: enabled);
  String displayName(int index) =>
      name.trim().isEmpty ? '角色${index + 1}' : name.trim();
  void dispose() {
    pos.dispose();
    neg.dispose();
  }
}

/// 已扣费拿到图、但落盘失败时保留的待保存图（审计 P0-4）：
/// bytes 留内存，错误条只给「重试保存」，绝不重发请求再扣一次。
/// 各阶段标志保证重试幂等：文件已写/已入画廊/已记账不重复。
class _PendingGenSave {
  final Uint8List bytes;
  final String filePath;
  final String prompt;
  final String uc;
  final String charPrompt;
  final List<CharSlotData> characters;
  final int seed;
  final String model;
  final int width;
  final int height;
  final String kind;
  final int refCount;
  final int steps;
  final double cfg;
  final int costAnlas;
  final bool inQuota;
  final String? accountId;
  final String? sourcePath;
  bool galleryAdded = false;
  GenImage? image;
  _PendingGenSave({
    required this.bytes,
    required this.filePath,
    required this.prompt,
    required this.uc,
    required this.charPrompt,
    required this.characters,
    required this.seed,
    required this.model,
    required this.width,
    required this.height,
    required this.kind,
    required this.refCount,
    required this.steps,
    required this.cfg,
    required this.costAnlas,
    required this.inQuota,
    required this.accountId,
    this.sourcePath,
  });
}

/// 生成参数快照（审计 P1-3）：入口冻结一份，整批与错误条重试共用。
/// 生成中改提示词/模型/尺寸/参考/切账号都不再漂移本批参数与记账；
/// 「同参数重试」名副其实，不再只锁种子。
class _GenSnapshot {
  final String token;
  final String? accountId;
  final ModelOption model;
  final String prompt;
  final String uc;
  final List<CharSlotData> characters;
  final bool charAutoPosition;
  final int width;
  final int height;
  final int steps;
  final double cfg;
  final String sampler;
  final String quality;
  final String ucPreset;
  final Img2ImgConfig? img2img;
  final List<PreciseRef> preciseRefs;
  final bool seedLocked;
  final int seed;
  final bool streamPreview;
  final int activeRefCount; // 截断后实际发送的精确参考张数
  const _GenSnapshot({
    required this.token,
    required this.accountId,
    required this.model,
    required this.prompt,
    required this.uc,
    required this.characters,
    required this.charAutoPosition,
    required this.width,
    required this.height,
    required this.steps,
    required this.cfg,
    required this.sampler,
    required this.quality,
    required this.ucPreset,
    required this.img2img,
    required this.preciseRefs,
    required this.seedLocked,
    required this.seed,
    required this.streamPreview,
    required this.activeRefCount,
  });

  String get charPromptText => joinedCharPrompt(characters);
  double get quotaPerImage => quotaPerImageFor(width, height, steps);
  bool get quotaEligible => quotaParamsEligible(
      isV5: model.isV5,
      width: width,
      height: height,
      steps: steps,
      hasImg2img: img2img != null);

  /// 非额度时单张基础 Anlas（图生图按强度折算，不含精确参考费）。
  int get baseAnlasPerImage =>
      img2img != null ? (18 * img2img!.strength).ceil().clamp(1, 99) : 18;
  int get refAnlasPerImage => activeRefCount * 5;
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
  // 生成会话序号：取消/新一轮生成都递增。旧请求在取消后才返回时
  // 靠序号识别为过期，绝不写状态/存图/弹错——旧实现只看 _batchCancel，
  // 取消后立刻再生成会把该标记重置，旧请求随后把新一轮的
  // _generating 清掉甚至并发第二张，是「卡生成中/状态错乱」一源。
  int _genSession = 0;
  bool _inpainting = false;
  DateTime? _genProgressAt; // 最近一次真实进展（开始/流式帧）时刻
  bool _genRealFrame = false;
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
  List<_CharEditor> _chars = [_CharEditor(CharSlotData())];
  List<CharSlotData> get _charData => _chars.map((e) => e.toData()).toList();
  String get _charPromptText => joinedCharPrompt(_charData);
  void _setCharacters(List<CharSlotData> list) {
    for (final e in _chars) {
      e.dispose();
    }
    _chars = list.map(_CharEditor.new).toList();
  }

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
  // 提示词历史快照（审计 P1）：自动/操作前/手动，落盘 index.json 上限 20
  List<PromptSnapshot> _promptHistory = [];

  PromptSnapshot _currentSnapshot(String label) => PromptSnapshot(
        createdAt: DateTime.now().millisecondsSinceEpoch,
        label: label,
        prompt: _prompt.text,
        uc: _uc.text,
        characters: _charData.map((c) => c.copy()).toList(),
      );

  /// 存快照：与最近一条内容相同则跳过（防自动快照刷屏），超上限丢最旧。
  void _pushPromptSnapshot(String label) {
    final snap = _currentSnapshot(label);
    if (_promptHistory.isNotEmpty &&
        _promptHistory.first.fingerprint == snap.fingerprint) {
      return;
    }
    _promptHistory = [snap, ..._promptHistory].take(20).toList();
    _saveIndex();
  }

  // 画廊/灵感图库保活：页面常驻主页 Stack，隐藏切换不销毁，
  // 滚动位置/筛选/已加载列表全保留，不再重载，也不用返回悬浮窗。
  bool _galleryVisible = false;
  bool _exploreVisible = false;
  Widget? _galleryPageCache;
  bool _galleryBuilt = false;
  int _galleryCacheRev = -1;
  final GlobalKey _galleryKey = GlobalKey();
  final ValueNotifier<int> _galleryRev = ValueNotifier(0);
  void _bumpGallery() {
    _galleryRev.value++;
    // 新图缩略图后台预生成，进画廊直接命中，不等滚动时现生成
    if (_images.isNotEmpty) ThumbCache.instance.request(_images.last.path);
  }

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
  // 生成入口同步守卫：_generating 在弹窗/权限等 await 之后才置位，
  // 窗口内第二次调用（连点/AI 批量/画廊重生）可穿过守卫并发双请求。
  // 入口第一行同步置位、finally 清除（审计 P0-3）。
  bool _genStarting = false;
  _PendingGenSave? _pendingGenSave;
  // 生成失败常驻错误条（P1-1）：原因+扣费说明+同参数重试，
  // 不随 Toast 消失；提示词/种子/参考图状态原样保留，用户关掉或重试才清。
  ({
    String reason,
    String chargeNote,
    int seed,
    int done,
    int total,
    int cooldownSecs,
    bool saveFailed,
    _GenSnapshot? snapshot
  })? _genError;
  // 504/502/503 重试冷却倒计时（秒）：服务端排队超时后防连撞网关，
  // 倒计时归零前重试按钮禁用。连续生成失败计数供批量间隔递增。
  final ValueNotifier<int> _retryCooldownN = ValueNotifier(0);
  Timer? _retryCooldownTimer;
  int _consecGenFailures = 0;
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
  int? _autoUpToken; // 自动超分持有的统一锁令牌，取消只取消自己
  bool _inpaintCancel = false;
  // 界面感知图片：当前氛围色调 + 凝聚动画触发序号
  final ValueNotifier<Color> _ambientN = ValueNotifier(AmbientTone.neutral);
  Color get _ambient => _ambientN.value;
  set _ambient(Color v) => _ambientN.value = v;
  String? _ambientPath;
  Timer? _ambientDebounce;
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
    // 切后台前把收藏防抖写落盘，防被系统杀进程丢收藏（审计 P1-4）
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _flushIndexDebounce();
    }
    if (_generating || _autoUpscaling) {
      AppLog.instance.info('后台生成',
          '生命周期=$state 前台=$_appForeground 生成中=$_generating 自动超分=$_autoUpscaling');
    }
    // 回前台状态同步：生成结果已实时写入 _images，刷新界面即可
    if (_appForeground && mounted) {
      setState(() {});
      // 账户条防过期（审计 P1-9）：距上次查询 >60s 自动刷新，
      // 外部生成/额度恢复后顶栏不再长期是旧值。静默刷新，
      // 失败只留过期标记不弹 Toast。
      final updated = _subUpdatedAt;
      if (updated == null ||
          DateTime.now().difference(updated) > const Duration(seconds: 60)) {
        _refreshSub(quiet: true);
      }
    }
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
    _ambientDebounce?.cancel();
    _flushIndexDebounce();
    _persistParams(immediate: true);
    _genTimer?.cancel();
    _mascotTimer?.cancel();
    _retryCooldownTimer?.cancel();
    _prompt.dispose();
    _uc.dispose();
    for (final e in _chars) {
      e.dispose();
    }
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
    // 原子写 + bak 回退 + 损坏留档；分段解析：一段坏不连坐其余
    // （旧版一个图片条目 cast 失败整组回默认，下次保存覆盖全丢）。
    final loaded = await loadIndexWithBackup(indexFile);
    if (loaded.archivedCorruptPath != null) {
      AppLog.instance.error('索引',
          'index.json 损坏已留档 ${loaded.archivedCorruptPath}，${loaded.recoveredFromBackup ? '已从 index.json.bak 恢复' : '无可用备份'}');
    }
    final data = loaded.data;
    if (data != null) {
      void segment(String name, void Function() fn) {
        try {
          fn();
        } catch (e) {
          AppLog.instance.error('索引', 'index 分段「$name」解析失败，跳过该段：$e');
        }
      }

      segment('images', () {
        final list = (data['images'] as List?) ?? const [];
        final parsed = <GenImage>[];
        var skipped = 0;
        for (final e in list) {
          try {
            if (e is! Map) {
              skipped++;
              continue;
            }
            final img = GenImage.fromJson(e.map((k, v) => MapEntry('$k', v)));
            if (img.path.isEmpty || !File(img.path).existsSync()) {
              skipped++;
              continue;
            }
            parsed.add(img);
          } catch (_) {
            skipped++;
          }
        }
        if (skipped > 0) {
          AppLog.instance.warn('索引', '图片索引跳过 $skipped 条坏/缺失条目');
        }
        _images = parsed;
        _current = _images.isEmpty ? 0 : _images.length - 1;
      });
      segment('prompt', () {
        if (data['prompt'] is String) _prompt.text = data['prompt'] as String;
        if (data['uc'] is String) _uc.text = data['uc'] as String;
      });
      segment('characters', () {
        _setCharacters(decodeCharacters(
            data['characters'], data['charPrompt'] as String?));
      });
      segment('seed', () {
        if (data['seed'] is num) _seed = (data['seed'] as num).toInt();
        _seedLocked = data['seedLocked'] == true;
      });
      segment('artistSlot', () {
        final slot = data['artistSlot'];
        if (slot is Map) {
          _slotStart = (slot['start'] as num?)?.toInt() ?? -1;
          _slotEnd = (slot['end'] as num?)?.toInt() ?? -1;
          _slotText = slot['text'] is String ? slot['text'] as String : '';
          _syncSlotHighlight();
        }
      });
      segment('fixed', () {
        _fixedMode = data['fixedMode'] == true;
        _artistTestMode = data['artistTestMode'] == true;
        _fixedSegs = ((data['fixedSegs'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => (
                  start: (e['start'] as num?)?.toInt() ?? -1,
                  end: (e['end'] as num?)?.toInt() ?? -1,
                  text: e['text'] is String ? e['text'] as String : '',
                ))
            .where((e) => e.text.isNotEmpty)
            .toList();
        _syncFixedHighlight();
        _syncSlotHighlight();
      });
      segment('promptHistory', () {
        _promptHistory = ((data['promptHistory'] as List?) ?? const [])
            .whereType<Map>()
            .map(PromptSnapshot.fromJson)
            .take(20)
            .toList();
      });
      segment('records', () {
        final parsed = <GenRecord>[];
        for (final e in (data['records'] as List?) ?? const []) {
          try {
            if (e is Map) {
              parsed
                  .add(GenRecord.fromJson(e.map((k, v) => MapEntry('$k', v))));
            }
          } catch (_) {}
        }
        _records = parsed;
      });
    }
    if (mounted) setState(() {});
    if (loaded.archivedCorruptPath != null && mounted) {
      _toastError(loaded.recoveredFromBackup
          ? '图库索引损坏，已从备份恢复（损坏文件已留档）'
          : '图库索引损坏且无可用备份，损坏文件已留档，图片文件仍在');
    }
    _updateAmbient();
    AppLog.instance.info('账户',
        '已加载 ${AccountManager.instance.accounts.length} 个账号，当前「${AccountManager.instance.active?.name ?? '无'}」');
    _refreshAllSubs();
    // 审计 P1-10：启动不索相册/通知权限，用到再申请
    // （通知：首次生成/开启后台生成；相册：设置页点按补开）。
    _maybeCheckUpdate();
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
    final result =
        await UpdateChecker.checkDetailed(preview: _settings.previewUpdate);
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
  // ignore: unused_element
  Future<void> _manualCheckUpdate() async {
    _toast('正在检查更新…');
    final result =
        await UpdateChecker.checkDetailed(preview: _settings.previewUpdate);
    if (!mounted) return;
    switch (result.status) {
      case UpdateCheckStatus.updateAvailable:
        _showUpdateDialog(result.info!);
      case UpdateCheckStatus.upToDate:
        _toast('已是最新版 v$kAppVersion');
      case UpdateCheckStatus.noApkYet:
        _toast('发现新版本 ${result.remoteTag}，安装包还在上传，稍后再试');
      case UpdateCheckStatus.failed:
        _toastError('检查更新失败，请确认网络后重试');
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
      Navigator.pop(context); // 关进度框
      final r = await UpdateChecker.install(apk);
      if (!mounted) return;
      if (r == 'need_permission') {
        _toast('已打开安装权限设置，允许后回来在设置里点「检查更新」即可安装');
      } else if (r == 'error') {
        _toastError('调起安装失败，可到 GitHub Release 手动下载');
      }
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      _toastError('更新下载失败：${friendlyError(e)}');
    } finally {
      progress.dispose();
    }
  }

  bool _savingIndex = false;
  bool _indexDirty = false;
  final List<Completer<void>> _indexWaiters = [];
  Timer? _indexDebounceTimer;

  /// 收藏等小变更防抖合并落盘（审计 P1-4）：连点收藏不再每次全量
  /// 序列化 4931 条 index，停手 1.2s 合并写一次；立即保存
  /// （生成/删除/复用等 [_saveIndex]）会取消待执行的防抖写，
  /// 因为它写的是最新全量状态。切后台/dispose 时 flush。
  void _saveIndexDebounced() {
    _indexDebounceTimer?.cancel();
    _indexDebounceTimer = Timer(const Duration(milliseconds: 1200), () {
      _indexDebounceTimer = null;
      _saveIndex();
    });
  }

  void _flushIndexDebounce() {
    if (_indexDebounceTimer == null) return;
    _indexDebounceTimer!.cancel();
    _indexDebounceTimer = null;
    _saveIndex();
  }

  /// 合并高频调用且等待者可感知失败：落盘失败阶段（已收图保存）
  /// 必须等到真正写完/报错，不能在合并窗口里误报成功。
  Future<void> _saveIndex() {
    // 立即写覆盖待执行的防抖写（写的是同一份最新全量状态）
    _indexDebounceTimer?.cancel();
    _indexDebounceTimer = null;
    if (_docsDir == null) return Future<void>.value();
    final completer = Completer<void>();
    _indexWaiters.add(completer);
    // 防 fire-and-forget 调用方造成未处理异步错误；await 调用方仍能拿到异常。
    completer.future.catchError((_) {});
    if (_savingIndex) {
      _indexDirty = true;
    } else {
      _runIndexSaveLoop();
    }
    return completer.future;
  }

  Future<void> _runIndexSaveLoop() async {
    _savingIndex = true;
    try {
      do {
        _indexDirty = false;
        final waiters = List<Completer<void>>.of(_indexWaiters);
        _indexWaiters.clear();
        try {
          await _writeIndex();
          for (final w in waiters) {
            if (!w.isCompleted) w.complete();
          }
        } catch (e, st) {
          AppLog.instance.error('索引', 'index.json 保存失败：$e');
          for (final w in waiters) {
            if (!w.isCompleted) w.completeError(e, st);
          }
        }
      } while (_indexDirty || _indexWaiters.isNotEmpty);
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
      'charPrompt': _charPromptText,
      'characters': _charData.map((e) => e.toJson()).toList(),
      'seed': _seed,
      'seedLocked': _seedLocked,
      'artistSlot': {'start': _slotStart, 'end': _slotEnd, 'text': _slotText},
      'fixedMode': _fixedMode,
      'artistTestMode': _artistTestMode,
      'fixedSegs': _fixedSegs
          .map((e) => {'start': e.start, 'end': e.end, 'text': e.text})
          .toList(),
      'promptHistory': _promptHistory.map((e) => e.toJson()).toList(),
      'records': _records.map((e) => e.toJson()).toList(),
    };
    final encoded = await compute(jsonEncode, data);
    // tmp + rename 原子替换 + bak 上一份，写一半被杀不截断主文件。
    await writeIndexAtomic(File('${_docsDir!.path}/index.json'), encoded);
  }

  /// 查询当前账号订阅。序号防竞态：切换账号后旧请求结果直接丢弃。
  /// [quiet] 自动刷新（回前台/开面板/生成失败后）失败不 Toast，
  /// 只设 _subError 过期标记，避免与生成错误双重报错。
  Future<void> _refreshSub({bool quiet = false}) async {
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
      if (!quiet) {
        _toastError('账户状态查询失败：$msg，检查网络或 Token 后重试');
      }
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

  /// 重新查询单个账号（账户面板 ⋯ 菜单）；当前账号走 _refreshSub 同步面板额度区，
  /// 非当前只更新列表摘要缓存。单请求，不并发。
  Future<void> _refreshOneSub(NovelAiAccount account) async {
    if (account.id == AccountManager.instance.activeId) {
      await _refreshSub();
      return;
    }
    final prev = AccountStatusStore.instance.of(account.id);
    AccountStatusStore.instance.set(
        account.id,
        AccountStatus(
            sub: prev?.sub, updatedAt: prev?.updatedAt, loading: true));
    try {
      final sub = await _api.subscription(account.token);
      AccountStatusStore.instance
          .set(account.id, AccountStatus(sub: sub, updatedAt: DateTime.now()));
    } catch (e) {
      AccountStatusStore.instance.set(
          account.id,
          AccountStatus(
              sub: prev?.sub,
              error: friendlyError(e),
              updatedAt: prev?.updatedAt));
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

  /// 错误分级：用户可见失败统一中文原因 + 重试按钮（静默只留日志）。
  void _toastError(String msg, {VoidCallback? onRetry}) {
    if (!mounted) return;
    AppLog.instance.warn('错误提示', msg);
    showTopToast(context, msg,
        isError: true,
        actionLabel: onRetry == null ? null : '重试',
        onAction: onRetry);
  }

  /// 真在额度内（审计 P1-10）：订阅有效且可用百分比 ≥ 本张消耗，
  /// 剩一点点不再误报免费、实际扣 Anlas。
  bool get _inQuota =>
      _sub != null &&
      inQuotaFor(
        isV5: _model.isV5,
        subActive: _sub!.active,
        usagePercent: _sub!.usagePercent,
        purchasedPercent: _sub!.purchasedPercent,
        width: _width,
        height: _height,
        steps: _steps,
        hasImg2img: _img2img != null,
      );

  /// 实际发送张数（api 硬截断后口径）：费用预览与记账不再按超限张数算。
  int get _activeRefCount =>
      truncatePreciseRefs(_preciseRefs, _model.isV5).kept.length;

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
    if (_inQuota && _activeRefCount == 0) {
      return '额度内生成 · 约 −${_quotaPerImage.toStringAsFixed(2)}%';
    }
    if (_inQuota) {
      return '额度内 · 精确参考 −${_activeRefCount * 5} Anlas';
    }
    return '约 −$_costAnlas Anlas';
  }

  /// 单行短费用（提示词面板底部/参数页顶行）：审计 P0 折行压叠修复，
  /// 如「额度内 · 参考−5」，永不折两行。
  String get _costTextShort => promptCostLabel(
      inQuota: _inQuota, refCount: _activeRefCount, costAnlas: _costAnlas);

  /// 按当前生图设置预估：每张消耗的 V5 额度 %（832×1216·23步 ≈0.06%，
  /// 随像素数与步数缩放）。
  double get _quotaPerImage => quotaPerImageFor(_width, _height, _steps);

  bool get _quotaEligible => quotaParamsEligible(
      isV5: _model.isV5,
      width: _width,
      height: _height,
      steps: _steps,
      hasImg2img: _img2img != null);

  /// (额度内张数, Anlas 张数)：额度先行，精确参考 5 Anlas/张，
  /// 额度耗尽后约 18 Anlas/张（图生图按强度折算）。
  (int, int) _estimateImages(Subscription sub) {
    final refCost = _activeRefCount * 5;
    final baseCost =
        _img2img != null ? (18 * _img2img!.strength).ceil().clamp(1, 99) : 18;
    var quotaImages = 0;
    var anlasLeft = sub.anlas;
    if (_quotaEligible && sub.active && _quotaPerImage > 0) {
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

  /// 额度低预警色（P1-6）：按当前参数估算还能生几张判定，
  /// ≤5 张红、≤20 张橙，其余 null（保持原蓝/墨色）。绝不用绿色。
  Color? _quotaWarnColor(Subscription sub) {
    final (quotaImgs, anlasImgs) = _estimateImages(sub);
    final total = quotaImgs + anlasImgs;
    if (total <= 5) return AppColors.red;
    if (total <= 20) return AppColors.orange;
    return null;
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
      // 自动超分阶段取消：停引擎并停整批，原图保留（提示由超分流程发）。
      // 只取消自己持有的超分任务，手动超分在跑时绝不误杀（P1-7）。
      _batchCancel = true;
      _autoUpCancel = true;
      if (UpscaleTaskLock.instance.isOwner(_autoUpToken)) {
        RealsrEngine.cancel();
      }
      return;
    }
    _batchCancel = true;
    _genSession++; // 旧请求返回即过期，不再污染状态
    _streamFrameN.value = null;
    _api.cancel();
    _genTimer?.cancel();
    if (mounted) {
      setState(() {
        _generating = false;
        _genStep = 0;
      });
    }
    AppLog.instance.breadcrumb(_batchTotal > 1 ? '取消整批生成' : '取消生成');
    _toast(_batchTotal > 1 ? '已取消整批生成' : '已取消生成');
    _refreshSub();
  }

  /// 把已收到的图落盘入画廊（幂等）：写文件 → 入画廊/记账 → 存索引。
  /// 任一步失败抛错，调用方保留 [_PendingGenSave] 只重试保存不重发。
  Future<GenImage> _persistGenerated(_PendingGenSave pending) async {
    final file = File(pending.filePath);
    await file.parent.create(recursive: true);
    final existing = await file.exists() ? await file.length() : -1;
    if (existing != pending.bytes.length) {
      await file.writeAsBytes(pending.bytes, flush: true);
      AppLog.instance
          .info('生成', '图片已保存 ${file.path} ${pending.bytes.length} 字节');
    }
    if (!pending.galleryAdded) {
      final img = GenImage(
        path: file.path,
        prompt: pending.prompt,
        uc: pending.uc,
        charPrompt: pending.charPrompt,
        characters: pending.characters,
        seed: pending.seed,
        model: pending.model,
        width: pending.width,
        height: pending.height,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        kind: pending.kind,
        refCount: pending.refCount,
        sourcePath: pending.sourcePath ?? '',
        steps: pending.steps,
        cfg: pending.cfg,
      );
      pending.image = img;
      _records.add(GenRecord(
        createdAt: img.createdAt,
        model: pending.model,
        costAnlas: pending.costAnlas,
        inQuota: pending.inQuota,
        feature: pending.kind == '局部重绘'
            ? '局部重绘'
            : pending.kind == '图生图'
                ? '图生图'
                : pending.refCount > 0
                    ? '精确参考'
                    : '文生图',
        accountId: pending.accountId,
      ));
      for (final a in _artistsInPrompt(pending.prompt)) {
        TestedArtistStore.instance.record(a);
      }
      pending.galleryAdded = true;
      if (mounted) {
        setState(() {
          _images.add(img);
          _bumpGallery();
          _current = _images.length - 1;
          _genStep = _steps;
          _streamFrameN.value = null;
          _coalesceKey++;
        });
      } else {
        _images.add(img);
        _current = _images.length - 1;
      }
      _ambientPath = null;
      _updateAmbient();
    }
    await _saveIndex();
    return pending.image!;
  }

  /// 错误条「重试保存」：只落盘保留的 bytes，绝不重新生成扣费。
  Future<void> _retrySavePending() async {
    final pending = _pendingGenSave;
    if (pending == null || _generating) return;
    try {
      final img = await _persistGenerated(pending);
      _pendingGenSave = null;
      if (mounted) setState(() => _genError = null);
      _toast('已保存到画廊（未重新生成，未重复扣费）');
      if (await _maybeAutoUpscale(img)) {
        _toast('保存完成 · 已自动超分');
      }
      _refreshSub();
    } catch (e) {
      AppLog.instance.error('生成', '重试保存仍失败：$e');
      if (mounted) {
        setState(() => _genError = (
              reason: '保存失败：${friendlyError(e)}',
              chargeNote: '图片已生成并保留在本机内存，点「重试保存」只落盘、不会重新生成扣费；先检查存储空间',
              seed: pending.seed,
              done: 0,
              total: 1,
              cooldownSecs: 0,
              saveFailed: true,
              snapshot: null,
            ));
      }
    }
  }

  /// 生成：batch>1 时严格顺序单图请求、每张间隔至少 2 秒，绝不并发
  /// （Xie 明确怕封号风险）。失败自动停并报告已完成数。
  /// [retrySeed] 非空时同参数重试：锁定失败那张的种子，只补单张顺序生成。
  Future<void> _generate(
      {int batch = 1,
      BuildContext? sheetContext,
      int? retrySeed,
      _GenSnapshot? snapshot}) async {
    // 同步守卫：入口立即置位，堵住弹窗/权限 await 窗口的并发穿透。
    // 忙碌时明示忽略，不再静默丢弃（审计 P1-4）。
    if (_generating || _genStarting) {
      _toast('生成中，已忽略本次点击（顺序单图，防并发扣费）');
      return;
    }
    // 冷却下沉入口统一拦截（审计 P1-1）：主按钮/批量/画廊重生/AI
    // 全部走这里，关错误条也绕不过，防繁忙时连撞网关/重复扣费。
    if (_retryCooldownN.value > 0) {
      _toast('服务端繁忙冷却中，还剩 ${_retryCooldownN.value} 秒，冷却结束再生成（防重复扣费）');
      return;
    }
    if (_pendingGenSave != null) {
      _toast('有已生成未保存的图片，先在错误条点「重试保存」');
      return;
    }
    _genStarting = true;
    try {
      await _generateInner(
          batch: batch,
          sheetContext: sheetContext,
          retrySeed: retrySeed,
          snapshot: snapshot);
    } finally {
      _genStarting = false;
    }
  }

  /// 冻结当前生成参数（审计 P1-3）；参考图深拷贝，账号/token 一并锁定。
  _GenSnapshot _captureGenSnapshot() {
    final refs = _preciseRefs.map((r) => r.copy()).toList();
    return _GenSnapshot(
      token: _token!,
      accountId: AccountManager.instance.activeId,
      model: _model,
      prompt: _prompt.text,
      uc: _uc.text,
      characters: _charData.map((c) => c.copy()).toList(),
      charAutoPosition: _settings.charAutoPosition,
      width: _width,
      height: _height,
      steps: _steps,
      cfg: _cfg,
      sampler: _sampler,
      quality: _quality,
      ucPreset: _ucPreset,
      img2img: _img2img?.copy(),
      preciseRefs: refs,
      seedLocked: _seedLocked,
      seed: _seed,
      streamPreview: _settings.streamPreview,
      activeRefCount: truncatePreciseRefs(refs, _model.isV5).kept.length,
    );
  }

  /// 生成前参考图预检（审计 P1-6）：文件缺失定位到具体哪张，
  /// 整批开始前就拦下，不发请求、不扣费、不等重试必失败。
  /// 返回 null 表示通过，否则为提示文案。
  String? _precheckRefFiles(_GenSnapshot snap) {
    final img2img = snap.img2img;
    if (img2img != null && !File(img2img.path).existsSync()) {
      return '图生图参考图文件已不存在（${img2img.path.split('/').last}），请重新选择后再生成（未发送，未扣费）';
    }
    final kept = truncatePreciseRefs(snap.preciseRefs, snap.model.isV5).kept;
    for (var i = 0; i < kept.length; i++) {
      if (!File(kept[i].path).existsSync()) {
        return '精确参考第 ${i + 1} 张（${kept[i].typeLabel}）文件已不存在（${kept[i].path.split('/').last}），请在精确参考面板移除或重选后再生成（未发送，未扣费）';
      }
    }
    return null;
  }

  Future<void> _generateInner(
      {int batch = 1,
      BuildContext? sheetContext,
      int? retrySeed,
      _GenSnapshot? snapshot}) async {
    if (_inpainting) {
      _toast('局部重绘进行中，完成后再生成');
      return;
    }
    // 重试走快照（token/账号已冻结），不再读当前账号状态。
    if (snapshot == null && (_token == null || _token!.isEmpty)) {
      _toast('先在设置里录入 NovelAI Token');
      _openSettings();
      return;
    }
    // 生成前画师名粘连检测（快照重试已检过，不重复弹窗）
    final glued = snapshot != null
        ? const <String>{}
        : <String>{
            ...findGluedArtists(_prompt.text),
            ...findGluedArtists(_uc.text),
            for (final c in _chars) ...findGluedArtists(c.pos.text),
            for (final c in _chars) ...findGluedArtists(c.neg.text),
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
        for (final c in [_prompt, _uc]) {
          c.text = fixGluedArtists(c.text);
        }
        for (final e in _chars) {
          e.pos.text = fixGluedArtists(e.pos.text);
          e.neg.text = fixGluedArtists(e.neg.text);
        }
        _saveIndex();
        if (mounted) setState(() {});
      }
    }
    if (snapshot == null) _persistParams(immediate: true);
    // 入口冻结快照：整批与重试共用，生成中改参数/切账号不漂移。
    final snap = snapshot ?? _captureGenSnapshot();
    final token = snap.token;
    // 参考图预检：缺失定位到具体哪张，整批开始前拦下（未发送未扣费）。
    final refProblem = _precheckRefFiles(snap);
    if (refProblem != null) {
      _toastError(refProblem);
      return;
    }
    // 图生图宽高比校验：与目标尺寸差太多会拉伸/裁切，先明示再生成。
    if (snap.img2img != null) {
      try {
        final raf = await File(snap.img2img!.path).open();
        final head = await raf.read(65536);
        await raf.close();
        final src = parseImageSizeHeader(head);
        if (src != null && src.$2 > 0) {
          final srcAspect = src.$1 / src.$2;
          final dstAspect = snap.width / snap.height;
          if ((srcAspect / dstAspect - 1).abs() > 0.25) {
            _toast(
                '图生图参考图 ${src.$1}×${src.$2} 与目标 ${snap.width}×${snap.height} 宽高比差较多，可能拉伸或裁切');
          }
        }
      } catch (_) {}
    }
    if (_genError != null && mounted) setState(() => _genError = null);
    AppLog.instance.breadcrumb(retrySeed != null
        ? '同参数重试单张 seed=$retrySeed'
        : batch > 1
            ? '批量生成 $batch 张（顺序单图）'
            : '点生成');
    _batchCancel = false;
    final session = ++_genSession;
    bool stale() => session != _genSession;
    _batchTotal = batch;
    var completed = 0;
    var autoUpDone = 0;
    String? lastImagePath;
    String? genFailure;
    // 批量费用护栏（审计 P1-4）：本地跟踪剩余额度/Anlas，
    // 额度中途耗尽暂停询问，不再静默转扣 Anlas。
    if (batch > 1 &&
        (_subUpdatedAt == null ||
            DateTime.now().difference(_subUpdatedAt!) >
                const Duration(seconds: 60))) {
      await _refreshSub(quiet: true);
    }
    double? quotaLeft =
        _sub == null ? null : _sub!.usagePercent + _sub!.purchasedPercent;
    int? anlasLeft = _sub?.anlas;
    final subActive = _sub?.active ?? false;
    bool snapInQuotaNow() =>
        snap.quotaEligible &&
        subActive &&
        quotaLeft != null &&
        quotaLeft >= snap.quotaPerImage * (1 - 1e-9);
    final startedInQuota = snapInQuotaNow();
    var askedCrossQuota = false;
    var stoppedForCost = false;
    // 后台生成：首次生成主动申请通知权限，随后前台服务保活全程。
    // 句柄配平（P1-8）：只还本轮自己的引用。
    await _ensureNotifyPermission();
    BackgroundGenHandle? bgHandle;
    if (_settings.backgroundGenerate) {
      bgHandle = await BackgroundGen.start(
          batch > 1 ? '批量生成中（共 $batch 张）' : '正在生成', '生成进行中，可切到后台或锁屏等待');
    }
    for (var i = 1; i <= batch; i++) {
      if (_batchCancel || stale()) break;
      if (i > 1) {
        // 顺序间隔：随机 3–6 秒节拍（同类客户端 RequestPacer 做法），
        // 连续失败再递增，避免繁忙时段连撞网关触发 504。
        final gapSecs =
            3 + _random.nextInt(4) + (_consecGenFailures * 2).clamp(0, 10);
        AppLog.instance.info('生成', '批量间隔 ${gapSecs}s 后发第 $i 张');
        await Future<void>.delayed(Duration(seconds: gapSecs));
        if (_batchCancel || stale()) break;
      }
      // 每张前费用复查（审计 P1-4）：额度中途耗尽暂停询问是否
      // 继续扣 Anlas；Anlas 不够本张直接停批，不发注定失败的请求。
      final thisInQuota = snapInQuotaNow();
      final thisCost =
          (thisInQuota ? 0 : snap.baseAnlasPerImage) + snap.refAnlasPerImage;
      if (startedInQuota && !thisInQuota && !askedCrossQuota && batch > 1) {
        askedCrossQuota = true;
        final remain = batch - i + 1;
        final remainCost =
            remain * (snap.baseAnlasPerImage + snap.refAnlasPerImage);
        bool? go;
        if (_appForeground && mounted) {
          go = await showDialog<bool>(
            context: sheetContext != null && sheetContext.mounted
                ? sheetContext
                : context,
            builder: (context) => AlertDialog(
              title: const Text('V5 额度已用完'),
              content: Text(
                  '已完成 $completed/$batch 张，剩余 $remain 张将改扣 Anlas，约 −$remainCost（每张约 −${snap.baseAnlasPerImage + snap.refAnlasPerImage}）。继续生成吗？'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('停止批量')),
                FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('继续扣 Anlas')),
              ],
            ),
          );
        }
        if (go != true) {
          stoppedForCost = true;
          AppLog.instance
              .warn('生成', '额度耗尽暂停：已完成 $completed/$batch，用户未确认继续扣 Anlas，停批');
          _toast('额度已用完，已停止批量（完成 $completed/$batch 张），未继续扣 Anlas');
          break;
        }
      }
      if (anlasLeft != null && thisCost > 0 && anlasLeft < thisCost) {
        stoppedForCost = true;
        AppLog.instance.warn('生成',
            'Anlas 不足本张费用 $thisCost（剩 $anlasLeft），停批 已完成 $completed/$batch');
        _toast('Anlas 余额不足本张费用（约 −$thisCost），已停止（完成 $completed/$batch 张）');
        break;
      }
      final seed = retrySeed ??
          (snap.seedLocked ? snap.seed : _random.nextInt(4294967295));
      setState(() {
        _generating = true;
        _streamFrameN.value = null;
        _genStep = 0;
        _batchIndex = i;
        _seed = seed;
      });
      _genProgressAt = DateTime.now();
      _genRealFrame = false;
      var watchdogFired = false;
      final imageStartedAt = DateTime.now();
      _genTimer?.cancel();
      _genTimer = Timer.periodic(const Duration(milliseconds: 500), (t) {
        if (!mounted || !_generating || stale()) {
          t.cancel();
          return;
        }
        // 看门狗：只按「距最后真实进展（响应头/帧，onProgress 无条件
        // 回调，与预览开关无关）」计时，阈值 210s 必须大于 api 各段
        // 超时（响应头等待 180s 最长），否则排队中的正常生成被误杀。
        // 触发按扣费不确定处理：冷却 + 刷新余额，区别于用户取消。
        final now = DateTime.now();
        const idleLimit = Duration(seconds: 210);
        final idleFor = now.difference(_genProgressAt ?? imageStartedAt);
        if (idleFor > idleLimit) {
          t.cancel();
          watchdogFired = true;
          AppLog.instance
              .error('生成', '看门狗触发：第$i/$batch张 ${idleFor.inSeconds}s 无进展，主动断开');
          AppLog.instance.breadcrumb('生成无进展超时断开 ${idleFor.inSeconds}s');
          _api.cancel();
          return;
        }
        if (!_genRealFrame && _genStep < snap.steps - 1) {
          _genStep++; // 模拟进度（首帧前），局部通知不重建整页
        }
        BackgroundGen.update(batch > 1 ? '批量生成中 $i/$batch' : '正在生成',
            '第 $_genStep/${snap.steps} 步',
            progress: snap.steps == 0 ? -1 : (_genStep * 100 ~/ snap.steps));
      });
      try {
        final bytes = await _api.generate(
          token: token,
          model: snap.model.id,
          prompt: snap.prompt,
          negativePrompt: snap.uc,
          characters: snap.characters,
          charAutoPosition: snap.charAutoPosition,
          width: snap.width,
          height: snap.height,
          steps: snap.steps,
          scale: snap.cfg,
          sampler: snap.sampler,
          seed: seed,
          qualityTags: snap.quality,
          ucPreset: snap.ucPreset,
          img2img: snap.img2img,
          preciseRefs: snap.preciseRefs,
          streamPreview: snap.streamPreview,
          onProgress: () {
            if (!stale()) _genProgressAt = DateTime.now();
          },
          onStreamFrame: (frame, stepIx) {
            if (stale()) return; // 取消后旧帧不回写界面
            _genRealFrame = true; // 步数以真实帧为准，计时器留作看门狗
            _genProgressAt = DateTime.now();
            final prevFrame = _streamFrameN.value;
            _streamFrameN.value = frame;
            // 流式中间帧每帧都是新 MemoryImage，不逐帧驱逐会在图片缓存里
            // 累积到 160MB 上限挤掉画廊/主页解码图，生图久了越用越卡
            if (prevFrame != null && !identical(prevFrame, frame)) {
              PaintingBinding.instance.imageCache.evict(MemoryImage(prevFrame));
            }
            if (stepIx != null) {
              _genStep = (stepIx + 1).clamp(0, snap.steps);
            } else if (_genStep < snap.steps - 1) {
              _genStep++;
            }
            BackgroundGen.update(batch > 1 ? '批量生成中 $i/$batch' : '正在生成',
                '第 $_genStep/${snap.steps} 步',
                progress:
                    snap.steps == 0 ? -1 : (_genStep * 100 ~/ snap.steps));
          },
        );
        if (!stale()) _genTimer?.cancel();
        if (_batchCancel || stale()) break; // 取消后返回的图不存、不写状态
        if (bytes.length < 1024 || !hasImageMagic(bytes)) {
          throw Exception('生成返回图片数据异常（${bytes.length} 字节），未保存');
        }
        // 已扣费拿到图：落盘失败与请求失败严格分开，保留 bytes
        // 只重试保存，绝不引导同种子重发再扣（审计 P0-4）。
        final pending = _PendingGenSave(
          bytes: bytes,
          filePath:
              '${_docsDir!.path}/images/${DateTime.now().millisecondsSinceEpoch}_$i.png',
          prompt: snap.prompt,
          uc: snap.uc,
          charPrompt: snap.charPromptText,
          characters: snap.characters,
          seed: seed,
          model: snap.model.id,
          width: snap.width,
          height: snap.height,
          kind: snap.img2img != null ? '图生图' : '文生图',
          refCount: snap.activeRefCount,
          steps: snap.steps,
          cfg: snap.cfg,
          costAnlas: thisCost,
          inQuota: thisInQuota,
          accountId: snap.accountId,
        );
        final GenImage img;
        try {
          img = await _persistGenerated(pending);
        } catch (e) {
          _pendingGenSave = pending;
          _mascotFlash(done: false);
          HapticFeedback.heavyImpact();
          AppLog.instance.error('生成', '已收图但保存失败，保留 bytes 待重试保存：$e');
          if (mounted) {
            setState(() => _genError = (
                  reason: '图片已生成，保存失败：${friendlyError(e)}',
                  chargeNote: '已保留图片在内存，点「重试保存」只落盘、不会重新生成扣费；先检查存储空间',
                  seed: seed,
                  done: completed,
                  total: batch,
                  cooldownSecs: 0,
                  saveFailed: true,
                  snapshot: snap,
                ));
          }
          genFailure = '保存失败：$e';
          break;
        }
        completed++;
        _consecGenFailures = 0;
        _api.noteGenSuccess();
        // 本地跟踪余额供下一张护栏复查（整批结束再刷新真实值）。
        if (thisInQuota && quotaLeft != null) {
          quotaLeft = quotaLeft - snap.quotaPerImage;
        }
        if (anlasLeft != null) anlasLeft = anlasLeft - thisCost;
        lastImagePath = img.path;
        // 生图后自动超分（顺序执行，批量时逐张完成后超分再下一张）
        if (await _maybeAutoUpscale(img)) {
          autoUpDone++;
          lastImagePath = _currentImage?.path ?? lastImagePath;
        }
      } catch (e) {
        if (!stale()) _genTimer?.cancel();
        genFailure = '$e';
        if (!_batchCancel && !stale()) {
          _mascotFlash(done: false);
          HapticFeedback.heavyImpact();
          AppLog.instance.breadcrumb('生成失败 第$i/$batch张 ${friendlyError(e)}');
          _consecGenFailures++;
          final failCode = e is ApiException ? e.statusCode : null;
          // 504 定性日志：端点已在 api 层记录，这里补能力条/路径，
          // 下次复发能直接判断是不是额度内排队问题。
          AppLog.instance.error('生成',
              '失败定性 HTTP=${failCode ?? '-'} model=${snap.model.id} 路径=${thisInQuota ? '额度内' : 'Anlas'} 能力条常规=${_sub?.usagePercent.toStringAsFixed(1) ?? '?'}% 额外=${_sub?.purchasedPercent.toStringAsFixed(1) ?? '?'}% Anlas=${_sub?.anlas ?? -1} 连续失败=$_consecGenFailures');
          // 冷却统一口径（审计 P1-1/P1-11）：429/500/超时/断连都纳入，
          // 504 基础 30s 且连续递增；本地预检未发送（notSent）不冷却。
          final uncertain = watchdogFired ||
              e is SocketException ||
              e is TimeoutException ||
              e is HttpException;
          final notSent = e is ApiException && e.notSent;
          final consec504 = failCode == 504 ? _api.note504() : 0;
          final cooldown = notSent
              ? 0
              : cooldownSecsFor(
                  statusCode: failCode,
                  uncertain: uncertain,
                  consecutive504: consec504);
          if (uncertain || cooldown > 0) _refreshSub(quiet: true);
          if (mounted) {
            // 常驻错误条：提示词/种子/参考图不动，重试只补这一张（单张顺序），
            // 不再像旧 Toast 那样把整批重跑一遍重复扣费。
            setState(() => _genError = (
                  reason:
                      watchdogFired ? '生成长时间无进展，已主动断开（看门狗）' : friendlyError(e),
                  chargeNote: (watchdogFired
                          ? '是否扣费不确定：已自动刷新余额，先看余额变化，确认没扣再等冷却结束重试，避免重复扣费'
                          : chargeNoteForError(e)) +
                      (failCode == 504 && thisInQuota
                          ? '。额度内排队优先级低于 Anlas 生成，繁忙时更易 504（不自动扣费，仅提示）'
                          : '') +
                      (consec504 > 1
                          ? '。已连续 $consec504 次 504，冷却递增到 $cooldown 秒'
                          : ''),
                  seed: seed,
                  done: completed,
                  total: batch,
                  cooldownSecs: cooldown,
                  saveFailed: false,
                  snapshot: snap,
                ));
            _startRetryCooldown(cooldown);
          }
          // 从提示词面板发起时错误条在面板后面，先 Toast 一声别让用户干等
          if (sheetContext != null && sheetContext.mounted) {
            _toastError('生成失败：${friendlyError(e)}，详情与重试在主页错误条');
          }
        }
        break;
      }
    }
    if (!stale()) _genTimer?.cancel();
    if (mounted && !stale()) {
      setState(() {
        _generating = false;
        _genStep = 0;
        _batchIndex = 0;
        _genDoneFlash = completed > 0 &&
            !_batchCancel &&
            !stoppedForCost &&
            _pendingGenSave == null;
      });
      if (completed > 0 &&
          !_batchCancel &&
          !stoppedForCost &&
          _pendingGenSave == null) {
        AppLog.instance.breadcrumb('生成完成 $completed/$batch 张');
        _mascotFlash(done: true);
        _toast(
            batch > 1
                ? '批量生成完成 $completed/$batch 张${autoUpDone > 0 ? ' · 已自动超分 $autoUpDone 张' : ''}'
                : autoUpDone > 0
                    ? '生成完成 · 已自动超分'
                    : '生成完成',
            badge: startedInQuota && snap.activeRefCount == 0
                ? 'V5额度 −${snap.quotaPerImage.toStringAsFixed(2)}%'
                : '−${(startedInQuota ? 0 : snap.baseAnlasPerImage) + snap.refAnlasPerImage} Anlas');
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
    if (!stale()) _batchTotal = 1;
    await BackgroundGen.stop(bgHandle); // 只还本轮句柄，过期轮次也要还
    // 后台完成通知：仅 App 不在前台时发，前台沿用应用内 Toast 不重复打扰
    if (_settings.notifyOnComplete &&
        !_appForeground &&
        !_batchCancel &&
        !stale()) {
      if (completed > 0) {
        await BackgroundGen.notifyResult(
          batch > 1 ? '批量生成完成 $completed/$batch 张' : '生成完成',
          autoUpDone > 0 ? '已自动超分 $autoUpDone 张，点按回到应用看图' : '点按回到应用看图',
          imagePath: lastImagePath,
        );
      } else if (genFailure != null) {
        await BackgroundGen.notifyResult('生成失败', genFailure);
      }
    }
    if (!stale()) _refreshSub();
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
    final sizeCheck = checkUpscaleSize(img.width, img.height, scale);
    if (!sizeCheck.ok) {
      AppLog.instance.warn('自动超分', '尺寸超限跳过：${sizeCheck.reason}');
      _toast('自动超分跳过：${sizeCheck.reason}');
      return false;
    }
    String? modelDirPath;
    if (model.downloadable) {
      if (!await UpscaleModelStore.isDownloaded(model, scale)) {
        AppLog.instance.warn('自动超分', '可选模型未下载，跳过：${model.label}');
        _toast('自动超分跳过：${model.label} 未下载，先在超分面板下载');
        return false;
      }
      modelDirPath = (await UpscaleModelStore.dirFor(model)).path;
    }
    if (!await RealsrEngine.isSupported()) {
      AppLog.instance.warn('自动超分', '设备不支持本地超分，跳过（原图保留）');
      _toast('自动超分跳过：设备不支持，原图保留');
      return false;
    }
    final outDir = Directory('${_docsDir!.path}/images');
    await outDir.create(recursive: true);
    final outputPath =
        '${outDir.path}/${upscaleOutputName('sr_auto', DateTime.now().microsecondsSinceEpoch, img.seed ^ img.width)}';
    // 统一超分锁（审计 P1-7）：手动超分在跑时自动超分明示跳过，
    // 不撞原生 BUSY 误报失败，也不拖住整批。抢锁后到 try 之间
    // 全是同步代码，不留锁泄漏窗口。
    final token = UpscaleTaskLock.instance.acquire('自动超分');
    if (token == null) {
      final owner = UpscaleTaskLock.instance.owner ?? '其他超分';
      AppLog.instance.warn('自动超分', '$owner 进行中，自动超分跳过（原图保留）');
      _toast('自动超分跳过：$owner 进行中，原图保留，可稍后手动超分');
      return false;
    }
    _autoUpToken = token;
    _autoUpscaling = true;
    _autoUpCancel = false;
    _autoUpN.value = (stage: '准备', percent: -1);
    AppLog.instance.info('自动超分',
        '开始 ${model.label} x$scale 擦除=$strip 深度=${st.upscaleDeep} 输入=${img.path}');
    final sub = RealsrEngine.progressStream().listen((e) {
      final raw = (e['percent'] as num?)?.toDouble() ?? -1;
      _autoUpN.value = (
        stage: e['stage'] as String? ?? _autoUpN.value?.stage ?? '放大',
        percent: normalizePercent(raw),
      );
      final cur = _autoUpN.value;
      if (cur == null) return;
      final pct = cur.percent;
      BackgroundGen.update(
          '自动超分中', '${cur.stage}${pct >= 0 ? ' ${(pct * 100).round()}%' : ''}',
          progress: pct >= 0 ? (pct * 100).round() : -1);
    }, onError: (_) {});
    try {
      final result = await RealsrEngine.upscale(
        inputPath: img.path,
        outputPath: outputPath,
        modelDirName: model.dirName,
        modelDirPath: modelDirPath,
        scale: scale,
        stripMetadata: strip,
        deepAntiWatermark: strip && st.upscaleDeep,
        customMetaEnabled: st.customMetaEnabled,
        customMetaPositive: st.customMetaPositive,
        customMetaNegative: st.customMetaNegative,
      ).timeout(kUpscaleTimeout, onTimeout: () {
        // 整体超时只取消自己持有的任务（审计 P1-7）。
        if (UpscaleTaskLock.instance.isOwner(token)) {
          RealsrEngine.cancel();
        }
        throw TimeoutException(
            '自动超分超过 ${kUpscaleTimeout.inMinutes} 分钟未完成，已终止（原图保留）');
      });
      await sub.cancel();
      if (_autoUpCancel) {
        try {
          await File(result.outputPath).delete();
        } catch (_) {}
        throw Exception('cancelled');
      }
      final up = GenImage(
        path: result.outputPath,
        // 已擦除副本不把原始提示词/种子落盘到 index.json（隐私残留）
        prompt: result.stripped ? '' : img.prompt,
        uc: result.stripped ? '' : img.uc,
        charPrompt: result.stripped ? '' : img.charPrompt,
        seed: result.stripped ? 0 : img.seed,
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
          _bumpGallery();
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
        _toastError('自动超分失败，原图已保留，可在详情里手动超分');
      }
      return false;
    } finally {
      UpscaleTaskLock.instance.release(token);
      if (_autoUpToken == token) _autoUpToken = null;
      _autoUpscaling = false;
      _autoUpN.value = null;
    }
  }

  /// 长按生成按钮：选批量张数，费用总额先确认。
  Future<void> _openBatchSheet({BuildContext? sheetContext}) async {
    if (_generating || _genStarting) {
      _toast('生成中，已忽略本次点击（顺序单图，防并发扣费）');
      return;
    }
    if (_retryCooldownN.value > 0) {
      _toast('服务端繁忙冷却中，还剩 ${_retryCooldownN.value} 秒，冷却结束再生成');
      return;
    }
    var count = 2;
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('批量生成（顺序单图）',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text('一张一张顺序请求，每张间隔至少 2 秒，绝不并发',
                  style: TextStyle(color: kGray, fontSize: 13)),
              const SizedBox(height: 16),
              Wrap(spacing: 8, children: [
                for (final n in [2, 4, 8])
                  ChoiceChip(
                    label: Text('$n 张'),
                    selected: count == n,
                    selectedColor: kBlue.withOpacity(0.10),
                    backgroundColor: AppColors.cardSolid,
                    side: BorderSide(
                        color: count == n
                            ? kBlue.withOpacity(0.30)
                            : AppColors.line),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.pill)),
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
                    style:
                        TextStyle(color: kBlue, fontWeight: FontWeight.w600)),
              ]),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Builder(builder: (context) {
                  // 明示额度跨界点（审计 P1-4）：前几张额度、后几张扣多少。
                  final plan = planBatch(
                    batch: count,
                    quotaEligible: _quotaEligible,
                    subActive: _sub?.active ?? false,
                    quotaPercentLeft: _sub == null
                        ? 0
                        : _sub!.usagePercent + _sub!.purchasedPercent,
                    perImagePercent: _quotaPerImage,
                    baseAnlasPerImage: _img2img != null
                        ? (18 * _img2img!.strength).ceil().clamp(1, 99)
                        : 18,
                    refAnlasPerImage: _activeRefCount * 5,
                  );
                  final text = plan.crossesQuota
                      ? '费用预览：前 ${plan.quotaImages} 张额度内，后 ${plan.anlasImages} 张约扣 ${plan.anlasCost} Anlas（共 $count 张，额度用完会暂停询问）'
                      : plan.quotaImages == count && _activeRefCount == 0
                          ? '费用预览：额度内约 −${(_quotaPerImage * count).toStringAsFixed(2)}%（共 $count 张）'
                          : '费用预览：约 −${plan.anlasCost} Anlas（共 $count 张${plan.quotaImages > 0 ? '，含额度内 ${plan.quotaImages} 张的参考费' : ''}）';
                  return Text(text,
                      style: TextStyle(fontSize: 13.5, color: kInk));
                }),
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
  /// 150ms 防抖（审计 P1-5）：圆点 scrub 快速扫过几十张时只提取
  /// 停稳的那张，不再并发几十次文件读；提取本身读缩略图。
  void _updateAmbient() {
    final img = _currentImage;
    if (!_settings.ambientTint || img == null) {
      _ambientDebounce?.cancel();
      if (_ambient != AmbientTone.neutral && mounted) {
        _ambient = AmbientTone.neutral;
      }
      _ambientPath = null;
      return;
    }
    if (_ambientPath == img.path) return;
    _ambientPath = img.path;
    _ambientDebounce?.cancel();
    _ambientDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted || _ambientPath != img.path) return;
      AmbientTone.extract(img.path).then((tone) {
        if (mounted && _ambientPath == img.path) {
          _ambient = tone; // 只刷新胶囊/操作台/氛围罩颜色层
        }
      });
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
    // 缩略图降并发（审计 P1-1）：离开画廊或生成中降到 1，
    // 不与生成/滚动抢 CPU；画廊可见且不在生成时恢复 2。幂等同步。
    ThumbCache.instance.setThrottled(!_galleryVisible || _generating);
    // 画廊/灵感图库覆盖时主页停动画（审计 P1-6）
    final homeCovered = _galleryVisible || _exploreVisible;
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
              child: TickerMode(
                enabled: !homeCovered,
                child: ValueListenableBuilder<Color>(
                  valueListenable: _ambientN,
                  builder: (c, tone, _) => AnimatedContainer(
                    duration: const Duration(milliseconds: 600),
                    curve: AppMotion.ease,
                    color: AmbientTone.wash(tone),
                  ),
                ),
              ),
            ),
            // 主页子树 TickerMode：画廊/探索可见时停看板娘呼吸/进度等
            // 一切动画，不在不透明保活层下持续 vsync/合成（审计 P1-6）
            TickerMode(
              enabled: !homeCovered,
              child: SafeArea(
                child: Column(
                  children: [
                    if (!_immersive)
                      RepaintBoundary(
                        child: ValueListenableBuilder<Color>(
                          valueListenable: _ambientN,
                          builder: (c, tone, _) =>
                              RepaintBoundary(child: _topBar(tone)),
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
                                            : Text(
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
                    if (!_immersive && _genError != null) _genErrorBar(),
                    if (!_immersive) _upscaleCapsule(),
                    if (!_immersive)
                      RepaintBoundary(
                        child: ValueListenableBuilder<Color>(
                          valueListenable: _ambientN,
                          builder: (c, tone, _) =>
                              RepaintBoundary(child: _bottomBar(tone)),
                        ),
                      ),
                  ],
                ),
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
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(
                          color: AppColors.frostedBorder, width: 0.5),
                      shadows: _capsuleShadow,
                      child: Container(
                        height: 24,
                        padding: const EdgeInsets.fromLTRB(9, 0, 5, 0),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Text('生成',
                              style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.4,
                                  color: AppColors.ink2)),
                          const SizedBox(width: 5),
                          Text('$_width×$_height',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                  fontFeatures: [
                                    FontFeature.tabularFigures()
                                  ])),
                          Icon(Icons.unfold_more_rounded,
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
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border:
                        Border.all(color: AppColors.frostedBorder, width: 0.5),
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
                                color: _seedLocked ? kBlue : AppColors.ink3),
                            const SizedBox(width: 4),
                            Text('$_seed',
                                style: TextStyle(
                                    fontSize: 12,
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
                              style: TextStyle(
                                  fontSize: 12,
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
            // 水苍玉 Q 版小人：常驻右下画廊键上方。位置随操作台走
            // （审计 UI P1）：底距 = 安全区 + 操作台高（约113）+ 间隙，
            // 错误条/超分胶囊出现时上移错位，不再固定 132 与实际高度脱节；
            // 画廊/探索覆盖时 Offstage 隐藏 + TickerMode 停呼吸动画，
            // 状态保留不重挂（审计 P1-6）。
            if (!_immersive && _settings.showMascot && !_funcOpen)
              ValueListenableBuilder<
                  ({
                    String stage,
                    double percent,
                    String inputPath,
                    int elapsed
                  })?>(
                valueListenable: UpscaleSheet.taskN,
                builder: (c, task, _) => Positioned(
                  right: 6,
                  bottom: MediaQuery.of(context).padding.bottom +
                      122 +
                      (_genError != null ? 112 : 0) +
                      (task != null ? 64 : 0),
                  child: Offstage(
                    offstage: homeCovered,
                    child: TickerMode(
                      enabled: !homeCovered,
                      child: MascotCompanion(mood: _mascotMood),
                    ),
                  ),
                ),
              ),
            // 保活层：首次打开才建，之后只切显隐，状态不丢不重载
            if (_galleryBuilt)
              Positioned.fill(
                child: Offstage(
                  offstage: !_galleryVisible,
                  child: TickerMode(
                    enabled: _galleryVisible,
                    child: ValueListenableBuilder<int>(
                      valueListenable: _galleryRev,
                      builder: (c, rev, _) {
                        // 同一 widget 实例会被 Flutter 跳过重建导致新图不刷新；
                        // 版本号变化时用同 GlobalKey 新建 widget，State 保留、列表刷新
                        if (_galleryPageCache == null ||
                            _galleryCacheRev != rev) {
                          _galleryCacheRev = rev;
                          _galleryPageCache = _buildGalleryPage(rev);
                        }
                        return _galleryPageCache!;
                      },
                    ),
                  ),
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
                            child: Pressable(
                              semanticLabel: '还原缩放',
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
                                  color: AppColors.badge,
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.pill),
                                  boxShadow: AppShadow.md,
                                ),
                                child: Text('还原',
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: kInk)),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  Pressable(
                    semanticLabel: '退出沉浸模式',
                    tooltip: '退出沉浸模式',
                    onTap: () => _exitImmersive('关闭钮'),
                    child: Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.badge,
                        shape: BoxShape.circle,
                        boxShadow: AppShadow.md,
                      ),
                      child: Icon(Icons.close, size: 19, color: kInk),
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
      {required Widget child,
      VoidCallback? onTap,
      Key? key,
      Color? tint,
      String? label}) {
    return Pressable(
      key: key,
      onTap: onTap,
      semanticLabel: label,
      child: Frosted(
        blur: 8,
        color: tint ?? AppColors.capsule,
        borderRadius: BorderRadius.circular(AppRadius.float),
        border: Border.all(color: AppColors.frostedBorder, width: 0.5),
        shadows: _capsuleShadow,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: child)),
        ),
      ),
    );
  }

  Widget _badge(String text, {Color? color}) {
    final c = color ?? AppColors.blueQuota;
    return Container(
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: c.withOpacity(0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Center(
        child: Text(text,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.1,
                color: c,
                fontFeatures: [FontFeature.tabularFigures()])),
      ),
    );
  }

  Widget _topBar(Color tone) {
    final capsuleTint = AmbientTone.capsule(tone);
    final sub = _sub;
    // 额度低预警（P1-6）：还能生 ≤20 张橙、≤5 张红，顶胶囊一眼可见
    final warn = sub == null ? null : _quotaWarnColor(sub);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: _capsule(
              tint: capsuleTint,
              key: _modelCapsuleKey,
              label: '选择模型，当前 ${_model.label}',
              onTap: _pickModel,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(_model.label,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: AppColors.ink)),
                const SizedBox(width: 3),
                Icon(Icons.keyboard_arrow_down_rounded,
                    size: 15, color: AppColors.ink3),
              ]),
            ),
          ),
          const SizedBox(width: 8),
          if (_model.isV5 && _settings.showQuota) ...[
            Expanded(
              child: _capsule(
                tint: capsuleTint,
                label: warn == null ? 'V5 额度，点按查看账号' : 'V5 额度偏低，点按查看账号',
                onTap: _openAccount,
                child: sub == null
                    ? Text('V5 —',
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
                              Text('V5',
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.4,
                                      color: AppColors.ink2)),
                              const SizedBox(width: 4),
                              Text(
                                  '${sub.usagePercent.toStringAsFixed(sub.usagePercent % 1 == 0 ? 0 : 1)}%',
                                  style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.2,
                                      color: warn ?? AppColors.blueQuota,
                                      fontFeatures: [
                                        FontFeature.tabularFigures()
                                      ])),
                              if (sub.purchasedPercent > 0) ...[
                                const SizedBox(width: 5),
                                _badge(
                                    '+${sub.purchasedPercent.toStringAsFixed(0)}%',
                                    color: warn),
                              ],
                            ]),
                            const SizedBox(height: 4),
                            LinearProgressIndicator(
                              value: (sub.usagePercent / 100).clamp(0.02, 1),
                              minHeight: 2.5,
                              backgroundColor: AppColors.fill2,
                              color: warn ?? AppColors.blueQuota,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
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
              label: warn == null ? 'Anlas 余额，点按查看账号' : 'Anlas 余额偏低，点按查看账号',
              onTap: _openAccount,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.auto_awesome, size: 13, color: warn ?? kBlue),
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
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                      color: warn ?? AppColors.ink,
                      fontFeatures: [FontFeature.tabularFigures()]),
                ),
                if (_inQuota) ...[
                  const SizedBox(width: 5),
                  _badge('额度内', color: warn),
                ],
                // 过期标记（审计 P1-9）：刷新失败时旧余额不再装当前值。
                if (sub != null && _subError != null) ...[
                  const SizedBox(width: 5),
                  _badge('数据过期', color: AppColors.orange),
                ],
              ]),
            ),
          ),
          const SizedBox(width: 8),
          Pressable(
            onTap: _openSettings,
            semanticLabel: '设置',
            tooltip: '设置',
            child: Frosted(
              blur: 8,
              color: capsuleTint,
              borderRadius:
                  const BorderRadius.all(Radius.circular(AppRadius.float)),
              border: Border.all(color: AppColors.frostedBorder, width: 0.5),
              shadows: _capsuleShadow,
              child: SizedBox(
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
            borderRadius: BorderRadius.circular(AppRadius.float),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x24000000),
                  blurRadius: 28,
                  offset: Offset(0, 12)),
            ],
          ),
          child: RepaintBoundary(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.float),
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
    final base = Image.file(File(img.path), fit: BoxFit.cover, cacheWidth: 1080,
        errorBuilder: (c, e, st) {
      AppLog.instance.error('主页', '图片加载失败 ${img.path} $e');
      return Container(
        color: kCard,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: Text('这张图片文件损坏或为空\n重新生成一张即可\n详情见设置→日志',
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
                  color: AppColors.frosted,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  shadows: AppShadow.md,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox(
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
                          style: TextStyle(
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
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                      ),
                      const SizedBox(width: 5),
                      GestureDetector(
                        onTap: _cancelGenerate,
                        child: Container(
                          width: 24,
                          height: 24,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                              color: AppColors.fill, shape: BoxShape.circle),
                          child: Icon(Icons.close, size: 14, color: kGray),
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
              borderRadius: BorderRadius.circular(AppRadius.float),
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
                      style: TextStyle(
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
      padding: const EdgeInsets.fromLTRB(16, 4, 80, 0),
      child: Row(
        children: [
          if (img != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                setState(() => img.favorite = !img.favorite);
                _saveIndexDebounced();
                _toast(img.favorite ? '已收藏' : '已取消收藏');
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color:
                      img.favorite ? kBlue.withOpacity(0.10) : AppColors.card,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                      color: img.favorite
                          ? kBlue.withOpacity(0.30)
                          : AppColors.line),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(img.favorite ? Icons.favorite : Icons.favorite_border,
                      size: 15, color: img.favorite ? kBlue : kGray),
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
              style: TextStyle(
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
              final rowWidth = count * 16.0 + 92; // 圆点组 + 12 间距 + 80 计数（四位数不换行）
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
                                      (i == end - 1 && end < _images.length))
                                  ? 4
                                  : 6,
                          height: i == _current
                              ? 6
                              : ((i == start && start > 0) ||
                                      (i == end - 1 && end < _images.length))
                                  ? 4
                                  : 6,
                          decoration: BoxDecoration(
                            color: i == _current
                                ? (_scrubbing ? kBlue : kInk)
                                : ((i == start && start > 0) ||
                                        (i == end - 1 && end < _images.length))
                                    ? AppColors.ink.withValues(alpha: 0.28)
                                    : AppColors.ink.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(AppRadius.pill),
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
                    width: 80,
                    child: Text('${_current + 1} / ${_images.length}',
                        maxLines: 1,
                        softWrap: false,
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
                color: AppColors.frosted,
                borderRadius: BorderRadius.circular(AppRadius.xl),
                shadows: AppShadow.md,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(7, 7, 13, 7),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.chip),
                      child: Image.file(File(_images[preview].path),
                          width: 42,
                          height: 52,
                          fit: BoxFit.cover,
                          cacheWidth: 126),
                    ),
                    const SizedBox(width: 10),
                    Text('${preview + 1}',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: kInk,
                            fontFeatures: [FontFeature.tabularFigures()])),
                    Text(' / ${_images.length}',
                        style: TextStyle(
                            fontSize: 12,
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

  /// 生成失败常驻错误条（P1-1）：操作台上方浅色警示卡，
  /// 原因 + 是否扣费 + 一键同参数重试（只补失败那张、单张顺序）+ 关闭。
  /// 提示词/种子/参考图状态不丢，假进度条逻辑不动。
  /// 超分后台进度胶囊：关面板后常驻操作台上方，点开回超分面板。
  Widget _upscaleCapsule() {
    return ValueListenableBuilder<
        ({String stage, double percent, String inputPath, int elapsed})?>(
      valueListenable: UpscaleSheet.taskN,
      builder: (c, task, _) {
        if (task == null) return const SizedBox.shrink();
        final pct = task.percent;
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Pressable(
            semanticLabel: '超分进行中，点按查看',
            onTap: () {
              GenImage? img;
              for (final e in _images) {
                if (e.path == task.inputPath) img = e;
              }
              _openUpscale(img ?? _currentImage);
            },
            child: Frosted(
              blur: 8,
              color: AppColors.cardSolid.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(AppRadius.pill),
              shadows: AppShadow.sm,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: Row(children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                            '超分中 · ${task.stage}${pct >= 0 ? ' ${(pct * 100).round()}%' : ''} · ${task.elapsed}秒',
                            style: const TextStyle(
                                fontSize: 12.5, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(
                          value: pct >= 0 ? pct.clamp(0.0, 1.0) : null,
                          minHeight: 3,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.chevron_right, size: 18),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }

  void _startRetryCooldown(int secs) {
    _retryCooldownTimer?.cancel();
    _retryCooldownN.value = secs;
    if (secs <= 0) return;
    _retryCooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_retryCooldownN.value <= 1) {
        _retryCooldownN.value = 0;
        t.cancel();
      } else {
        _retryCooldownN.value--;
      }
    });
  }

  Widget _genErrorBar() {
    final err = _genError!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        decoration: BoxDecoration(
          color: AppColors.warnBg,
          borderRadius: BorderRadius.circular(AppRadius.float),
          border: Border.all(color: AppColors.orange.withOpacity(0.35)),
          boxShadow: AppShadow.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded,
                size: 19, color: AppColors.orange),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    err.saveFailed
                        ? '图片已生成，保存失败'
                        : err.total > 1
                            ? '第 ${err.done + 1} 张生成失败（已完成 ${err.done}/${err.total}，已自动停止）'
                            : '生成失败',
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink),
                  ),
                  const SizedBox(height: 2),
                  Text(err.reason,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, height: 1.45, color: AppColors.ink2)),
                  const SizedBox(height: 2),
                  Text(err.chargeNote,
                      style: TextStyle(
                          fontSize: 12,
                          height: 1.45,
                          color: AppColors.warnText)),
                  const SizedBox(height: 8),
                  ValueListenableBuilder<int>(
                    valueListenable: _retryCooldownN,
                    builder: (c, cool, _) => Pressable(
                      semanticLabel: err.saveFailed ? '重试保存' : '同参数重试这张',
                      onTap: (_generating || (!err.saveFailed && cool > 0))
                          ? null
                          : () {
                              HapticFeedback.mediumImpact();
                              if (err.saveFailed) {
                                _retrySavePending();
                              } else {
                                _generate(
                                    batch: 1,
                                    retrySeed: err.seed,
                                    snapshot: err.snapshot);
                              }
                            },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 7),
                        decoration: BoxDecoration(
                          color: (!err.saveFailed && cool > 0)
                              ? AppColors.blue.withOpacity(0.45)
                              : AppColors.blue,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        child: Text(
                          err.saveFailed
                              ? '重试保存（不重新生成）'
                              : cool > 0
                                  ? '等服务端缓一缓（${cool}s 后可重试）'
                                  : err.total > 1
                                      ? '同参数重试这张（只补 1 张）'
                                      : '同参数重试',
                          style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Pressable(
              semanticLabel: '关闭错误提示',
              tooltip: '关闭',
              onTap: () async {
                HapticFeedback.selectionClick();
                if (err.saveFailed && _pendingGenSave != null) {
                  // 关闭即丢弃已扣费生成的图，必须确认。
                  final discard = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('丢弃未保存的图片？'),
                      content: const Text('这张图已生成（可能已扣费）但还没保存到画廊，关闭后将无法找回。'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('保留')),
                        FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('丢弃')),
                      ],
                    ),
                  );
                  if (discard != true || !mounted) return;
                  _pendingGenSave = null;
                }
                AppLog.instance.breadcrumb('关闭生成错误条');
                // 关错误条不清冷却（审计 P1-1）：冷却在生成入口统一
                // 拦截，关条绕不过，防连撞网关/重复扣费。
                if (mounted) setState(() => _genError = null);
              },
              child: Padding(
                padding: const EdgeInsets.all(4),
                child:
                    Icon(Icons.close_rounded, size: 17, color: AppColors.ink2),
              ),
            ),
          ],
        ),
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
    return Pressable(
      semanticLabel: _generating ? '生成中，点按取消' : '$label，长按批量生成',
      onTap: () {
        if (_generating) {
          // 取消方式由设置决定：点按整钮 / 显示取消文字时点按取消；
          // 长按模式下点按不取消，防误触。
          if (cancelMode != CancelMode.longPress) {
            HapticFeedback.lightImpact();
            _cancelGenerate();
          }
        } else {
          HapticFeedback.mediumImpact();
          _generate(sheetContext: sheetContext);
        }
      },
      onLongPress: () {
        HapticFeedback.selectionClick();
        if (_generating) {
          if (cancelMode == CancelMode.longPress) _cancelGenerate();
        } else {
          AppLog.instance.breadcrumb('长按生成打开批量');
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
                    onTap: () {
                      HapticFeedback.lightImpact();
                      _cancelGenerate();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.22),
                        borderRadius: BorderRadius.circular(AppRadius.chip),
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
                  color: AppColors.cardSolid,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
      child: Frosted(
        blur: 8,
        color: AmbientTone.dock(tone),
        borderRadius: BorderRadius.circular(AppRadius.float),
        shadows: AppShadow.md,
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                      child: _toolButton(Icons.image_outlined,
                          _img2img != null ? '图生图·用' : '图生图', _openImg2ImgPanel,
                          active: _img2img != null)),
                  const SizedBox(width: 5),
                  Expanded(
                      child: _toolButton(Icons.zoom_in, '超分',
                          () => _openUpscale(_currentImage))),
                  const SizedBox(width: 5),
                  Expanded(
                      child: _toolButton(
                          Icons.person_search_outlined,
                          _activeRefCount > 0
                              ? '精确参考 ×$_activeRefCount'
                              : '精确参考',
                          _openPrecisePanel,
                          active: _activeRefCount > 0)),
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
                      child: _dockButton(Icons.tune, '提示词', _openPromptSheet)),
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
    return Pressable(
      onTap: onTap,
      semanticLabel: label,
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
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    color: active ? kBlue : kInk)),
          ],
        ),
      ),
    );
  }

  Widget _dockButton(IconData icon, String label, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      semanticLabel: label,
      child: Container(
        height: 46,
        decoration: BoxDecoration(
          color: AppColors.fill,
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: AppColors.ink2),
            const SizedBox(height: 3),
            Text(label,
                style: TextStyle(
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
    // 按使用频次排序：越常用越靠下（近「更多」钮与拇指），
    // 同频次保持原顺序；上次用过的标小蓝点。计数持久化在设置里。
    final counts = _settings.funcMenuCounts;
    final trayCount = ArtistTrayStore.instance.items.value.length;
    final raw = <(String, IconData, String, VoidCallback)>[
      (
        'tray',
        Icons.palette_outlined,
        trayCount == 0 ? '画师托盘' : '托盘×$trayCount',
        _openArtistTray
      ),
      (
        'inpaint',
        Icons.brush_outlined,
        '局部重绘',
        () => _openInpaint(_currentImage)
      ),
      ('presets', Icons.bookmark_outline, '提示词预设', _openPresets),
      ('assistant', Icons.auto_awesome_outlined, 'AI 助手', _openAiAssistant),
    ];
    final order = List.generate(raw.length, (i) => i)
      ..sort((a, b) {
        final d = (counts[raw[a].$1] ?? 0).compareTo(counts[raw[b].$1] ?? 0);
        return d != 0 ? d : a.compareTo(b);
      });
    final items = [for (final i in order) raw[i]];
    return Positioned.fill(
      child: GestureDetector(
        onTap: () => setState(() => _funcOpen = false),
        child: Container(
          color: AppColors.scrim,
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
                          child: Pressable(
                            semanticLabel: items[i].$3,
                            onTap: () {
                              setState(() => _funcOpen = false);
                              _settings.funcMenuCounts[items[i].$1] =
                                  (counts[items[i].$1] ?? 0) + 1;
                              _settings.funcMenuLast = items[i].$1;
                              SettingsStore.instance.save();
                              items[i].$4();
                            },
                            child: Frosted(
                              blur: 8,
                              color: AppColors.capsule,
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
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
                                        child: Icon(items[i].$2,
                                            size: 18, color: kBlue),
                                      ),
                                      const SizedBox(width: 9),
                                      Text(items[i].$3,
                                          style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                              letterSpacing: -0.15,
                                              color: kInk)),
                                      if (_settings.funcMenuLast ==
                                          items[i].$1) ...[
                                        const SizedBox(width: 7),
                                        Container(
                                          width: 7,
                                          height: 7,
                                          decoration: BoxDecoration(
                                            color: kBlue,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                      ],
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
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(img.favorite ? Icons.favorite : Icons.favorite_border,
                color: kBlue),
            title: Text(img.favorite ? '取消收藏' : '收藏'),
            onTap: () {
              Navigator.pop(context);
              setState(() => img.favorite = !img.favorite);
              _saveIndexDebounced();
              _toast(img.favorite ? '已收藏' : '已取消收藏');
            },
          ),
          ListTile(
            leading: Icon(Icons.zoom_in, color: kBlue),
            title: const Text('超分放大'),
            subtitle: const Text('本地放大 · 不耗 Anlas'),
            onTap: () {
              Navigator.pop(context);
              _openUpscale(img);
            },
          ),
          ListTile(
            leading: Icon(Icons.brush_outlined, color: kBlue),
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
        '${outDir.path}/${upscaleOutputName('sr', DateTime.now().microsecondsSinceEpoch, img.seed ^ img.height)}';
    showUpscaleSheet(
      context,
      inputPath: img.path,
      outputPath: outputPath,
      alreadyUpscaledLabel:
          img.kind == '超分' && img.scaleLabel.isNotEmpty ? img.scaleLabel : null,
      onDone: (result, model, scale, stripped) {
        final up = GenImage(
          path: result.outputPath,
          prompt: result.stripped ? '' : img.prompt,
          uc: result.stripped ? '' : img.uc,
          charPrompt: result.stripped ? '' : img.charPrompt,
          seed: result.stripped ? 0 : img.seed,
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
          _bumpGallery();
          _current = _images.length - 1;
        });
        _saveIndex();
        _toast(result.check != null
            ? '超分完成 · ${result.check!.summary}'
            : '超分完成（${model.label} x$scale）');
      },
    );
  }

  /// 重绘费用口径（审计 P1-2）：按统一发送尺寸估算，额度内明示。
  ({int width, int height, int cost, bool inQuota, String text}) _inpaintCost(
      GenImage img) {
    final (w, h) = inpaintTargetSize(img.width, img.height);
    final inQuota = _sub != null &&
        inQuotaFor(
          isV5: _model.isV5,
          subActive: _sub!.active,
          usagePercent: _sub!.usagePercent,
          purchasedPercent: _sub!.purchasedPercent,
          width: w,
          height: h,
          steps: _steps,
          hasImg2img: false,
        );
    final cost = inQuota ? 0 : inpaintCostAnlas(w, h, _steps);
    final scaled = w != img.width || h != img.height;
    return (
      width: w,
      height: h,
      cost: cost,
      inQuota: inQuota,
      text:
          '${inQuota ? '额度内 · 约 −${quotaPerImageFor(w, h, _steps).toStringAsFixed(2)}%' : '约 −$cost Anlas'} · 发送 $w×$h${scaled ? '（原图 ${img.width}×${img.height} 等比缩放）' : ''} · 顺序单图',
    );
  }

  void _openInpaint(GenImage? img) {
    if (_generating || _genStarting || _inpainting) {
      _toast('生成进行中，完成后再局部重绘');
      return;
    }
    if (img == null) {
      _toast('先生成或选择一张图片');
      return;
    }
    if (_token == null || _token!.isEmpty) {
      _toast('先在设置里录入 NovelAI Token');
      _openSettings();
      return;
    }
    final cost = _inpaintCost(img);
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
            costText: cost.text,
            isV5: _model.isV5,
            hasPreciseRefs: _activeRefCount > 0,
            cooldownListenable: _retryCooldownN,
            onCancel: _cancelInpaint,
            onGenerate: (maskPng, prompt, width, height) =>
                _generateInpaint(img, maskPng, prompt, width, height),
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

  /// 重绘取消（审计 P1-2）：代次+断连接，与主页取消同一语义，
  /// 不再把用户锁在页面里等 api 超时。
  void _cancelInpaint() {
    if (!_inpainting) return;
    _inpaintCancel = true;
    _api.cancel();
    AppLog.instance.breadcrumb('取消局部重绘');
  }

  Future<void> _generateInpaint(GenImage img, Uint8List maskPng, String prompt,
      int width, int height) async {
    if (_generating || _genStarting || _inpainting || _pendingGenSave != null) {
      throw Exception('已有生成进行中，请等它完成（顺序单图，防并发扣费）');
    }
    // 与主页共用冷却（审计 P1-1/P1-2）：504 后重绘也不能立刻重发。
    if (_retryCooldownN.value > 0) {
      throw Exception('服务端繁忙冷却中，还剩 ${_retryCooldownN.value} 秒，冷却结束再重绘（防重复扣费）');
    }
    _inpainting = true;
    _inpaintCancel = false;
    try {
      await _generateInpaintGuarded(img, maskPng, prompt, width, height);
    } finally {
      _inpainting = false;
    }
  }

  Future<void> _generateInpaintGuarded(GenImage img, Uint8List maskPng,
      String prompt, int width, int height) async {
    await _ensureNotifyPermission();
    BackgroundGenHandle? bgHandle;
    if (_settings.backgroundGenerate) {
      bgHandle = await BackgroundGen.start('局部重绘中', '生成进行中，可切到后台或锁屏等待');
    }
    try {
      await _generateInpaintInner(img, maskPng, prompt, width, height);
    } catch (e) {
      if (_settings.notifyOnComplete && !_appForeground && !_inpaintCancel) {
        await BackgroundGen.notifyResult('局部重绘失败', '$e');
      }
      rethrow;
    } finally {
      await BackgroundGen.stop(bgHandle);
    }
  }

  Future<void> _generateInpaintInner(GenImage img, Uint8List maskPng,
      String prompt, int width, int height) async {
    // 入口冻结参数（审计 P1-3 同口径）：生成中改参数/切账号不漂移。
    final token = _token!;
    final accountId = AccountManager.instance.activeId;
    final model = _model;
    final uc = _uc.text;
    final characters = _charData.map((c) => c.copy()).toList();
    final steps = _steps;
    final cfg = _cfg;
    final seed = _seedLocked ? _seed : _random.nextInt(4294967295);
    // 费用按实际发送尺寸（页面按原图真实像素算的统一尺寸）记账。
    final costInQuota = _sub != null &&
        inQuotaFor(
          isV5: model.isV5,
          subActive: _sub!.active,
          usagePercent: _sub!.usagePercent,
          purchasedPercent: _sub!.purchasedPercent,
          width: width,
          height: height,
          steps: steps,
          hasImg2img: false,
        );
    final costInfo = (
      cost: costInQuota ? 0 : inpaintCostAnlas(width, height, steps),
      inQuota: costInQuota,
    );
    // 原图与蒙版统一尺寸（审计 P1-2）：大图先等比缩放副本再发送，
    // 不再原图整包 + 蒙版 1536 两套口径。
    Uint8List? scaledBytes;
    if (width != img.width || height != img.height) {
      final raw = await File(img.path).readAsBytes();
      final codec = await ui.instantiateImageCodec(raw,
          targetWidth: width, targetHeight: height);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      if (data == null) {
        throw Exception('原图缩放失败，未发送请求（未扣费），换一张图再试');
      }
      scaledBytes = data.buffer.asUint8List();
    }
    if (_inpaintCancel) throw Exception('已取消局部重绘');
    // 看门狗（审计 P1-2）：按真实进展计时，210s 无进展主动断开，
    // 按扣费不确定处理（冷却+刷余额），区别于用户取消。
    var progressAt = DateTime.now();
    var watchdogFired = false;
    final watchdog = Timer.periodic(const Duration(seconds: 1), (t) {
      if (DateTime.now().difference(progressAt) >
          const Duration(seconds: 210)) {
        t.cancel();
        watchdogFired = true;
        AppLog.instance.error('局部重绘', '看门狗触发：210s 无进展，主动断开');
        _api.cancel();
      }
    });
    final Uint8List bytes;
    try {
      // V5 局部重绘与精确参考不兼容：重绘时不发送精确参考
      bytes = await _api.generate(
        token: token,
        model: model.id,
        prompt: prompt,
        negativePrompt: uc,
        characters: characters,
        charAutoPosition: _settings.charAutoPosition,
        width: width,
        height: height,
        steps: steps,
        scale: cfg,
        sampler: _sampler,
        seed: seed,
        qualityTags: _quality,
        ucPreset: _ucPreset,
        inpaint: InpaintConfig(
            path: img.path,
            maskPng: maskPng,
            prompt: prompt,
            imageBytes: scaledBytes),
        onProgress: () => progressAt = DateTime.now(),
      );
    } catch (e) {
      watchdog.cancel();
      if (_inpaintCancel && !watchdogFired) {
        _refreshSub(quiet: true);
        throw Exception('已取消局部重绘');
      }
      // 失败与主页一致语义（审计 P1-2）：扣费说明+冷却+刷新余额，
      // 不再只弹通用 Toast 立刻可重发。
      final failCode = e is ApiException ? e.statusCode : null;
      final uncertain = watchdogFired ||
          e is SocketException ||
          e is TimeoutException ||
          e is HttpException;
      final notSent = e is ApiException && e.notSent;
      final consec504 = failCode == 504 ? _api.note504() : 0;
      final cooldown = notSent
          ? 0
          : cooldownSecsFor(
              statusCode: failCode,
              uncertain: uncertain,
              consecutive504: consec504);
      _startRetryCooldown(cooldown);
      _refreshSub(quiet: true);
      final reason = watchdogFired ? '局部重绘长时间无进展，已主动断开（看门狗）' : friendlyError(e);
      throw Exception('$reason。${chargeNoteForError(e)}'
          '${cooldown > 0 ? '。冷却 $cooldown 秒后可重试' : ''}');
    }
    watchdog.cancel();
    _api.noteGenSuccess();
    if (bytes.length < 1024 || !hasImageMagic(bytes)) {
      throw Exception('局部重绘返回图片数据异常（${bytes.length} 字节），未保存');
    }
    final pending = _PendingGenSave(
      bytes: bytes,
      filePath:
          '${_docsDir!.path}/images/${DateTime.now().millisecondsSinceEpoch}.png',
      prompt: prompt,
      uc: uc,
      charPrompt: joinedCharPrompt(characters),
      characters: characters,
      seed: seed,
      model: model.id,
      width: width,
      height: height,
      kind: '局部重绘',
      refCount: 0,
      steps: steps,
      cfg: cfg,
      costAnlas: costInfo.cost,
      inQuota: costInfo.inQuota,
      accountId: accountId,
      sourcePath: img.path,
    );
    final GenImage out;
    try {
      out = await _persistGenerated(pending);
      if (mounted) setState(() => _seed = seed);
    } catch (e) {
      // 已生成未保存：保留 bytes 回主页错误条重试保存，不引导重发。
      _pendingGenSave = pending;
      if (mounted) {
        setState(() => _genError = (
              reason: '局部重绘图片已生成，保存失败：${friendlyError(e)}',
              chargeNote: '已保留图片在内存，回主页点「重试保存」只落盘、不会重新生成扣费',
              seed: seed,
              done: 0,
              total: 1,
              cooldownSecs: 0,
              saveFailed: true,
              snapshot: null,
            ));
      }
      throw Exception('图片已生成但保存失败，已保留：回主页错误条点「重试保存」，不要重新生成');
    }
    _refreshSub(quiet: true);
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
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Icon(Icons.photo_library_outlined, color: kBlue),
            title: const Text('从相册选择'),
            onTap: () => Navigator.pop(context, 'album'),
          ),
          ListTile(
            leading: Icon(Icons.grid_view_outlined, color: kBlue),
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
        backgroundColor: AppColors.cardSolid,
        shape: const RoundedRectangleBorder(
            borderRadius:
                BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
        builder: (context) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.edge),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('从画廊选择',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              SizedBox(
                height: MediaQuery.of(context).size.height * 0.62,
                child: GridView.builder(
                  physics: const ClampingScrollPhysics(),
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
                        borderRadius: BorderRadius.circular(AppRadius.chip),
                        child: Image.file(File(img.path),
                            fit: BoxFit.cover, cacheWidth: 240),
                      ),
                    );
                  },
                ),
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
                    final picked = await _pickImagePath();
                    if (picked != null) {
                      // 入选即缩放副本（审计 P1-6），大原图不整包发送。
                      final path = await _scaledRefCopy(picked);
                      setState(() => _img2img = Img2ImgConfig(path: path));
                      setSheet(() {});
                    }
                  },
                  child: Container(
                    height: 150,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: kCard,
                      borderRadius: BorderRadius.circular(AppRadius.xl),
                    ),
                    child: cfg == null
                        ? Column(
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
                            borderRadius: BorderRadius.circular(AppRadius.xl),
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
                              borderRadius: BorderRadius.circular(AppRadius.lg),
                            ),
                            child: Text(label,
                                style: const TextStyle(fontSize: 12.5)),
                          ),
                        ),
                      ),
                    const Spacer(),
                    Text(cfg.strength.toStringAsFixed(2),
                        style: TextStyle(color: kBlue)),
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
                        style: TextStyle(color: kBlue)),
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
                        style: TextStyle(color: kGray, fontSize: 12.5)),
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

  /// 精确参考面板（审计 P0+P1）：实底、费用只在标题行一处、类型 2x2、
  /// 强度预设/推荐区刻度/吸附 1.0/点数值输入、缩略图大图预览、
  /// 删除撤销、多图管理（排序/批量启停/复制配置）、当前图一键设为参考。
  void _openPrecisePanel() {
    var sheetAlive = true;
    showFrostedPanel(
      context,
      dragToClose: true,
      opaque: true, // P0：近不透明实底，身后图/气泡不透出
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheet) {
          final isV5 = _model.isV5;
          final maxRefs = preciseRefLimit(isV5);
          final active = _activeRefCount;
          final current = _currentImage;
          Widget addButton({
            required IconData icon,
            required String label,
            required VoidCallback onTap,
            bool muted = false,
          }) =>
              GestureDetector(
                onTap: onTap,
                child: Container(
                  height: 46,
                  decoration: BoxDecoration(
                    color: muted ? AppColors.fill2 : kBlue.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                        color: muted
                            ? Colors.transparent
                            : kBlue.withOpacity(0.30),
                        width: 1),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, color: muted ? kGray : kBlue, size: 18),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: muted ? kGray : kBlueDark,
                                fontSize: 14,
                                fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ),
              );
          Widget batchChip(String label, VoidCallback onTap) => GestureDetector(
                onTap: onTap,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.cardSolid,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: kBlueDark)),
                ),
              );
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
                    // 标题行：状态（费用唯一一处）放这里，空态不显示费用
                    Row(children: [
                      const Text('精确参考',
                          style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3)),
                      const SizedBox(width: 8),
                      Text(isV5 ? 'V5' : 'V4.5',
                          style: TextStyle(color: kGray, fontSize: 12.5)),
                      const Spacer(),
                      if (active > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: kBlue.withOpacity(0.10),
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                          ),
                          child: Text('已启用 $active 张 · 本次 +${active * 5} Anlas',
                              style: TextStyle(
                                  color: kBlueDark,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ])),
                        )
                      else if (_preciseRefs.isNotEmpty)
                        Text('未启用',
                            style: TextStyle(color: kGray, fontSize: 12.5)),
                    ]),
                    if (_preciseRefs.length >= 2) ...[
                      const SizedBox(height: 10),
                      Row(children: [
                        Text('多图管理',
                            style: TextStyle(
                                color: kGray,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600)),
                        const Spacer(),
                        batchChip(
                            '全部启用',
                            () => setSheet(() {
                                  // 只启用到模型上限（审计 P1-5），
                                  // 服装参考在 V4.5 不启用。
                                  var n = 0;
                                  for (final r in _preciseRefs) {
                                    final ok = n < maxRefs &&
                                        (isV5 || r.type != 'costume');
                                    r.enabled = ok;
                                    if (ok) n++;
                                  }
                                })),
                        const SizedBox(width: 8),
                        batchChip(
                            '全部停用',
                            () => setSheet(() {
                                  for (final r in _preciseRefs) {
                                    r.enabled = false;
                                  }
                                })),
                      ]),
                    ],
                    const SizedBox(height: 14),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        children: [
                          if (_preciseRefs.isEmpty)
                            Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: kCard,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.xl),
                              ),
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Icon(Icons.photo_library_outlined,
                                          color: kBlue, size: 20),
                                      const SizedBox(width: 8),
                                      const Text('还没有参考图',
                                          style: TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600)),
                                    ]),
                                    const SizedBox(height: 10),
                                    Text(
                                        '示例用法：\n'
                                        '· 锁长相：放角色图，类型选「角色」\n'
                                        '· 借画风：放喜欢的画风图，类型选「风格」\n'
                                        '· 换衣服：放服装图，类型选「服装」\n'
                                        '可叠多张（上限 $maxRefs 张），每张单独开关、单独调强度；'
                                        '也可以把当前图一键设为参考。',
                                        style: TextStyle(
                                            color: kGray,
                                            fontSize: 13,
                                            height: 1.55)),
                                  ]),
                            ),
                          for (var i = 0; i < _preciseRefs.length; i++)
                            _preciseCard(i, isV5, setSheet,
                                sheetAlive: () => sheetAlive),
                          if (_preciseRefs.length < maxRefs)
                            Row(children: [
                              Expanded(
                                child: addButton(
                                  icon: Icons.add,
                                  label: '添加参考图',
                                  onTap: () async {
                                    final picked = await _pickImagePath();
                                    if (picked != null && sheetAlive) {
                                      final path = await _scaledRefCopy(picked);
                                      if (!sheetAlive) return;
                                      setState(() => _preciseRefs
                                          .add(PreciseRef(path: path)));
                                      setSheet(() {});
                                    }
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: addButton(
                                  icon: Icons.image_outlined,
                                  label: '当前图设为参考',
                                  muted: current == null,
                                  onTap: () async {
                                    if (current == null) {
                                      _toast('画廊还没有当前图，先生成一张');
                                      return;
                                    }
                                    if (_preciseRefs
                                        .any((r) => r.path == current.path)) {
                                      _toast('当前图已在参考图中');
                                      return;
                                    }
                                    final path =
                                        await _scaledRefCopy(current.path);
                                    if (!sheetAlive) return;
                                    setState(() => _preciseRefs
                                        .add(PreciseRef(path: path)));
                                    setSheet(() {});
                                    _toast('已把当前图设为参考图 ${_preciseRefs.length}');
                                  },
                                ),
                              ),
                            ])
                          else
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text('已达上限 $maxRefs 张，删一张才能再加',
                                  textAlign: TextAlign.center,
                                  style:
                                      TextStyle(color: kGray, fontSize: 12.5)),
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
                              borderRadius:
                                  BorderRadius.circular(AppRadius.lg))),
                      onPressed: () {
                        setState(() {});
                        Navigator.pop(context);
                      },
                      child: const Text('完成'),
                    ),
                  ]),
                ),
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      sheetAlive = false;
      // 点遮罩/下滑关闭也要刷新主页徽章与费用，不只靠「完成」
      if (mounted) setState(() {});
    });
  }

  /// 点缩略图看大图：双指缩放，点空白或右上角关闭。
  void _previewPreciseRef(PreciseRef r, int i) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withOpacity(0.88),
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              onPressed: () => Navigator.pop(dialogContext),
              icon: const Icon(Icons.close, color: Colors.white),
              tooltip: '关闭',
            ),
          ),
          Flexible(
            child: InteractiveViewer(
              maxScale: 4,
              child: Image.file(File(r.path),
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Padding(
                        padding: EdgeInsets.all(32),
                        child: Text('图片文件已不存在',
                            style: TextStyle(color: Colors.white)),
                      )),
            ),
          ),
          const SizedBox(height: 12),
          Text('参考图 ${i + 1} · ${r.typeLabel}',
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text('双指缩放 · 点空白处关闭',
              style: TextStyle(
                  color: Colors.white.withOpacity(0.65), fontSize: 12)),
        ]),
      ),
    );
  }

  /// 点数值徽章手动输入（滑杆拖不准时的精确入口），超范围自动夹紧。
  Future<void> _editPreciseValue({
    required String title,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onSubmit,
    required StateSetter setSheet,
  }) async {
    final controller = TextEditingController(text: value.toStringAsFixed(2));
    String? error;
    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.xl)),
          title: Text(title, style: const TextStyle(fontSize: 16)),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              helperText:
                  '范围 ${min.toStringAsFixed(min == min.roundToDouble() ? 0 : 2)}–${max.toStringAsFixed(max == max.roundToDouble() ? 0 : 2)}，超出自动夹紧',
              errorText: error,
            ),
            onSubmitted: (_) {
              final v = double.tryParse(controller.text.trim());
              if (v == null) {
                setDialog(() => error = '请输入数字，如 0.7');
              } else {
                Navigator.pop(dialogContext, v);
              }
            },
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kBlue),
              onPressed: () {
                final v = double.tryParse(controller.text.trim());
                if (v == null) {
                  setDialog(() => error = '请输入数字，如 0.7');
                } else {
                  Navigator.pop(dialogContext, v);
                }
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    Future.delayed(const Duration(milliseconds: 350), controller.dispose);
    if (result != null && mounted) {
      setSheet(() => onSubmit(result.clamp(min, max).toDouble()));
    }
  }

  Widget _preciseCard(int i, bool isV5, StateSetter setSheet,
      {required bool Function() sheetAlive}) {
    final r = _preciseRefs[i];
    final types = <(String, String)>[
      ('character', '角色'),
      ('style', '风格'),
      ('character&style', '角色与风格'),
      ('costume', isV5 ? '服装' : '服装 · V5专属'),
    ];
    Widget valueBadge(String text, {VoidCallback? onTap}) => GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: kBlue.withOpacity(0.10),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(text,
                  style: TextStyle(
                      color: kBlueDark,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()])),
              if (onTap != null) ...[
                const SizedBox(width: 3),
                Icon(Icons.edit_outlined, size: 11, color: kBlueDark),
              ],
            ]),
          ),
        );
    Widget sliderRow({
      required String label,
      required double value,
      required double displayValue,
      required ValueChanged<double> onChanged,
      required VoidCallback onValueTap,
      String leftLabel = '弱',
      String rightLabel = '强',
    }) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(label,
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: kGray)),
          const Spacer(),
          valueBadge(displayValue.toStringAsFixed(2), onTap: onValueTap),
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
        Row(children: [
          Text(leftLabel, style: TextStyle(color: kGray, fontSize: 11)),
          const Spacer(),
          Text(rightLabel, style: TextStyle(color: kGray, fontSize: 11)),
        ]),
      ]);
    }

    Widget typeChip((String, String) t) {
      final selected = r.type == t.$1;
      final disabled = !isV5 && t.$1 == 'costume';
      return GestureDetector(
        onTap: disabled
            ? () => _toast('服装参考是 V5 专属')
            : () => setSheet(() => r.type = t.$1),
        child: Container(
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? kBlue.withOpacity(0.12) : AppColors.cardSolid,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: selected ? kBlue.withOpacity(0.45) : Colors.transparent,
              width: 1,
            ),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (selected) ...[
              Icon(Icons.check, size: 15, color: kBlueDark),
              const SizedBox(width: 3),
            ],
            Flexible(
              child: Text(t.$2,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: disabled
                          ? kGray.withOpacity(0.45)
                          : selected
                              ? kBlueDark
                              : kInk)),
            ),
          ]),
        ),
      );
    }

    Widget miniBtn(IconData icon, String label, VoidCallback? onTap,
            {bool danger = false}) =>
        GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.cardSolid,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon,
                  size: 14,
                  color: onTap == null
                      ? kGray.withOpacity(0.4)
                      : danger
                          ? AppColors.red
                          : kBlueDark),
              const SizedBox(width: 4),
              Text(label,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: onTap == null
                          ? kGray.withOpacity(0.4)
                          : danger
                              ? AppColors.red
                              : kBlueDark)),
            ]),
          ),
        );

    // V5 强度刻度带：非线性滑杆位置 0.3–0.4 = 推荐区 0.6–0.8，中点刻度 = 1.0
    Widget strengthScale() => LayoutBuilder(builder: (context, c) {
          final w = c.maxWidth;
          final labelStyle = TextStyle(color: kGray, fontSize: 11);
          return Column(children: [
            SizedBox(
              height: 8,
              child: Stack(children: [
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: AppColors.fill2,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                ),
                Positioned(
                  left: w * 0.30,
                  width: w * 0.10,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    decoration: BoxDecoration(
                      color: kBlue.withOpacity(0.45),
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                ),
                Positioned(
                  left: w * 0.5 - 0.75,
                  width: 1.5,
                  top: 0,
                  bottom: 0,
                  child: Container(color: kBlueDark),
                ),
              ]),
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: 16,
              child: Stack(children: [
                Positioned(left: 0, child: Text('弱 0', style: labelStyle)),
                Positioned(
                  left: (w * 0.32 - 36).clamp(0.0, w - 72),
                  width: 72,
                  child: Text('推荐 0.6–0.8',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: kBlueDark,
                          fontSize: 11,
                          fontWeight: FontWeight.w600)),
                ),
                Positioned(
                  left: w * 0.5 - 14,
                  width: 28,
                  child: Text('1.0',
                      textAlign: TextAlign.center, style: labelStyle),
                ),
                Positioned(right: 0, child: Text('强 5', style: labelStyle)),
              ]),
            ),
          ]);
        });

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(AppRadius.xl),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // 头行：放大缩略图（裁切填满、点开大图）+ 编号/状态 + 开关（删除移到底部拉开距离）
        Row(children: [
          GestureDetector(
            onTap: () => _previewPreciseRef(r, i),
            child: Stack(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.chip),
                child: Image.file(File(r.path),
                    width: 64,
                    height: 80,
                    fit: BoxFit.cover,
                    cacheWidth: 256,
                    errorBuilder: (_, __, ___) => Container(
                          width: 64,
                          height: 80,
                          color: AppColors.fill2,
                          child: Icon(Icons.broken_image_outlined,
                              color: kGray, size: 22),
                        )),
              ),
              Positioned(
                right: 4,
                bottom: 4,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.45),
                    shape: BoxShape.circle,
                  ),
                  child:
                      const Icon(Icons.zoom_in, color: Colors.white, size: 13),
                ),
              ),
            ]),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('参考图 ${i + 1}',
                    style: const TextStyle(
                        fontSize: 14.5, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(r.enabled ? '已启用 · 生成时发送' : '已停用 · 生成时不发送',
                    style: TextStyle(color: kGray, fontSize: 12)),
                const SizedBox(height: 3),
                Text('点缩略图看大图',
                    style: TextStyle(
                        color: kGray.withOpacity(0.75), fontSize: 11.5)),
              ],
            ),
          ),
          IosSwitch(
            compact: true,
            value: r.enabled,
            onChanged: (v) {
              if (v && !isV5 && r.type == 'costume') {
                _toast('服装参考是 V5 专属，V4.5 不能启用');
                return;
              }
              if (v && _activeRefCount >= preciseRefLimit(isV5)) {
                _toast(
                    '已达${isV5 ? ' V5' : ' V4.5'}上限 ${preciseRefLimit(isV5)} 张，先停用一张');
                return;
              }
              setSheet(() => r.enabled = v);
            },
          ),
        ]),
        const SizedBox(height: 12),
        // 类型 2x2：完整显示不截断（「角色与风格」不再被等宽四格挤掉）
        Row(children: [
          Expanded(child: typeChip(types[0])),
          const SizedBox(width: 8),
          Expanded(child: typeChip(types[1])),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: typeChip(types[2])),
          const SizedBox(width: 8),
          Expanded(child: typeChip(types[3])),
        ]),
        const SizedBox(height: 8),
        Text(r.typeHint,
            style: TextStyle(color: kGray, fontSize: 12.5, height: 1.35)),
        const SizedBox(height: 12),
        if (isV5) ...[
          // 强度预设档 + 非线性滑杆（中点=1.0，吸附 1.0，数值可点输入）
          Row(children: [
            Text('强度',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600, color: kGray)),
            const Spacer(),
            valueBadge(r.strength.toStringAsFixed(2),
                onTap: () => _editPreciseValue(
                      title: '参考图 ${i + 1} 强度',
                      value: r.strength,
                      min: 0,
                      max: 5,
                      onSubmit: (v) => r.strength = v,
                      setSheet: setSheet,
                    )),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 5, runSpacing: 5, children: [
            for (final (label, v) in [
              ('弱', 0.5),
              ('推荐', 0.7),
              ('强', 1.0),
              ('极强', 1.5),
            ])
              GestureDetector(
                onTap: () => setSheet(() => r.strength = v),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: (r.strength - v).abs() < 0.01
                        ? kBlue.withOpacity(0.14)
                        : AppColors.cardSolid,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: (r.strength - v).abs() < 0.01
                          ? kBlue.withOpacity(0.45)
                          : Colors.transparent,
                    ),
                  ),
                  child: Text('$label ${v.toStringAsFixed(1)}',
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: (r.strength - v).abs() < 0.01
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: (r.strength - v).abs() < 0.01
                              ? kBlueDark
                              : kInk)),
                ),
              ),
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
              // 非线性：滑杆中点对应强度 1.0，右半段拉伸到 5
              value: (r.strength <= 1
                      ? r.strength / 2
                      : 0.5 + (r.strength - 1) / 8)
                  .clamp(0, 1)
                  .toDouble(),
              min: 0,
              max: 1,
              onChanged: (v) => setSheet(() {
                var s = v <= 0.5 ? v * 2 : 1 + (v - 0.5) * 8;
                if ((s - 1).abs() <= 0.06) s = 1; // 吸附 1.0
                r.strength = s;
              }),
            ),
          ),
          strengthScale(),
          if (r.strength > 1.5) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.warnBg,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(children: [
                Icon(Icons.warning_amber_outlined,
                    size: 16, color: AppColors.orange),
                const SizedBox(width: 7),
                Expanded(
                  child: Text('强度过高容易锁死构图与姿势，提示词改动可能不生效；一般先试 1.5 以内。',
                      style: TextStyle(
                          color: AppColors.warnText,
                          fontSize: 12,
                          height: 1.35)),
                ),
              ]),
            ),
          ],
          const SizedBox(height: 10),
        ] else ...[
          sliderRow(
            label: '强度（0–1）',
            value: r.strength.clamp(0, 1).toDouble(),
            // 显示与发送一致（审计 P1-5）：V5 的 5.0 在 V4.5 显示钳制值 1.00
            displayValue: r.strength.clamp(0, 1).toDouble(),
            onChanged: (v) => r.strength = v,
            onValueTap: () => _editPreciseValue(
              title: '参考图 ${i + 1} 强度',
              value: r.strength,
              min: 0,
              max: 1,
              onSubmit: (v) => r.strength = v,
              setSheet: setSheet,
            ),
          ),
          const SizedBox(height: 6),
          sliderRow(
            label: '保真度',
            value: r.fidelity,
            displayValue: r.fidelity,
            onChanged: (v) => r.fidelity = v,
            onValueTap: () => _editPreciseValue(
              title: '参考图 ${i + 1} 保真度',
              value: r.fidelity,
              min: 0,
              max: 1,
              onSubmit: (v) => r.fidelity = v,
              setSheet: setSheet,
            ),
            leftLabel: '低',
            rightLabel: '高',
          ),
          const SizedBox(height: 10),
        ],
        if (isV5 && (r.type == 'character' || r.type == 'character&style'))
          Container(
            decoration: BoxDecoration(
              color: AppColors.cardSolid,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: SettingSwitchRow(
              compact: true,
              title: '优先同款服装',
              subtitle: '开启连同款服装一起参考；关闭只锁长相，服装听提示词。',
              value: r.preferOutfit,
              onChanged: (v) => setSheet(() => r.preferOutfit = v),
            ),
          )
        else if (isV5)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.info_outline, size: 14, color: kGray.withOpacity(0.8)),
            const SizedBox(width: 6),
            Expanded(
              child: Text('「优先同款服装」只对角色 / 角色与风格生效，当前类型不参考服装归属，所以不显示该开关。',
                  style: TextStyle(color: kGray, fontSize: 12, height: 1.35)),
            ),
          ]),
        const SizedBox(height: 12),
        // 卡片底部管理行：排序/复制配置/删除，与头行开关拉开距离防误触
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (_preciseRefs.length > 1) ...[
            miniBtn(
                Icons.arrow_upward,
                '上移',
                i > 0
                    ? () => setSheet(() {
                          final t = _preciseRefs[i - 1];
                          _preciseRefs[i - 1] = _preciseRefs[i];
                          _preciseRefs[i] = t;
                        })
                    : null),
            miniBtn(
                Icons.arrow_downward,
                '下移',
                i < _preciseRefs.length - 1
                    ? () => setSheet(() {
                          final t = _preciseRefs[i + 1];
                          _preciseRefs[i + 1] = _preciseRefs[i];
                          _preciseRefs[i] = t;
                        })
                    : null),
            miniBtn(Icons.content_copy_outlined, '复制配置到全部', () {
              HapticFeedback.selectionClick();
              AppLog.instance.breadcrumb('复制参考图配置到全部');
              setSheet(() {
                for (final other in _preciseRefs) {
                  if (!identical(other, r)) other.copyConfigFrom(r);
                }
              });
              _toast('已把参考图 ${i + 1} 的类型与强度复制到全部 '
                  '${_preciseRefs.length} 张（启用开关不变）');
            }),
          ],
          miniBtn(Icons.delete_outline, '删除', () {
            final removed = r;
            setState(() => _preciseRefs.removeAt(i));
            setSheet(() {});
            _toastUndo('已删除参考图 ${i + 1}', () {
              if (!mounted) return;
              setState(() => _preciseRefs.insert(
                  i.clamp(0, _preciseRefs.length), removed));
              if (sheetAlive()) setSheet(() {});
            });
          }, danger: true),
        ]),
      ]),
    );
  }

  Future<String> _saveRefBytes(Uint8List bytes, String name) async {
    final dir = Directory('${_docsDir!.path}/refs');
    await dir.create(recursive: true);
    final file =
        File('${dir.path}/${DateTime.now().millisecondsSinceEpoch}_$name');
    await file.writeAsBytes(bytes);
    return _scaledRefCopy(file.path);
  }

  /// 参考图入选时生成缩放副本（审计 P1-6）：长边 >1536 的相册原图
  /// 不再整包 base64 发送；副本存 refs 目录，同文件版本复用。
  /// 本来就小的图原样返回原路径。失败回落原图不阻断入选。
  Future<String> _scaledRefCopy(String path) async {
    try {
      final file = File(path);
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.notFound) return path;
      final raf = await file.open();
      final head = await raf.read(65536);
      await raf.close();
      final size = parseImageSizeHeader(head);
      int w, h;
      Uint8List? raw;
      if (size != null) {
        w = size.$1;
        h = size.$2;
      } else {
        raw = await file.readAsBytes();
        final codec = await ui.instantiateImageCodec(raw);
        final frame = await codec.getNextFrame();
        w = frame.image.width;
        h = frame.image.height;
        frame.image.dispose();
        codec.dispose();
      }
      final longSide = w > h ? w : h;
      if (longSide <= 1536) return path;
      final scale = 1536 / longSide;
      final tw = (w * scale).round().clamp(1, 1536);
      final th = (h * scale).round().clamp(1, 1536);
      final dir = Directory('${_docsDir!.path}/refs');
      await dir.create(recursive: true);
      final key =
          '${path.hashCode}_${stat.size}_${stat.modified.millisecondsSinceEpoch}';
      final out = File('${dir.path}/scaled_$key.png');
      if (await out.exists() && await out.length() > 0) return out.path;
      raw ??= await file.readAsBytes();
      final codec = await ui.instantiateImageCodec(raw,
          targetWidth: tw, targetHeight: th);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      if (data == null) return path;
      await out.writeAsBytes(data.buffer.asUint8List(), flush: true);
      AppLog.instance.info('参考图', '缩放副本 $w×$h -> $tw×$th ${out.path}');
      return out.path;
    } catch (e) {
      AppLog.instance.warn('参考图', '缩放副本失败，用原图：$e');
      return path;
    }
  }

  /// 切模型时精确参考限额处理（审计 P1-5）：超上限/服装参考
  /// 明确停用并回告，不再静默全发或改类型。返回提示文案或 null。
  String? _applyModelRefLimits(ModelOption model) {
    if (model.isV5) return null;
    final limit = preciseRefLimit(false);
    var enabled = 0;
    var disabledOver = 0;
    var disabledCostume = 0;
    var clamped = 0;
    for (final r in _preciseRefs) {
      if (!r.enabled) continue;
      if (r.type == 'costume') {
        r.enabled = false;
        disabledCostume++;
      } else if (enabled >= limit) {
        r.enabled = false;
        disabledOver++;
      } else {
        enabled++;
        if (r.strength > 1) clamped++;
      }
    }
    if (disabledOver == 0 && disabledCostume == 0 && clamped == 0) {
      return null;
    }
    final parts = <String>[
      if (disabledOver > 0) '超 V4.5 上限 $limit 张，已停用 $disabledOver 张',
      if (disabledCostume > 0) '服装参考是 V5 专属，已停用 $disabledCostume 张',
      if (clamped > 0) '$clamped 张强度超过 1，发送时按 1 钳制',
    ];
    return '精确参考：${parts.join('；')}';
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
      final note = _applyModelRefLimits(picked);
      if (note != null) {
        if (mounted) setState(() {});
        _toast(note);
      }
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
              color: AppColors.frosted,
              borderRadius: BorderRadius.circular(AppRadius.panel),
              border: Border.all(color: AppColors.frostedBorder, width: 0.5),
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
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(icon, size: 15, color: AppColors.ink2),
                          const SizedBox(width: 5),
                          Text(label,
                              style: TextStyle(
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
                        Text('种子',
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
                            borderRadius: BorderRadius.circular(AppRadius.pill),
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
                                    fontSize: 12,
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
                            decoration: BoxDecoration(
                                color: AppColors.fill, shape: BoxShape.circle),
                            child: Icon(Icons.close_rounded,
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
                        style: TextStyle(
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
                            borderRadius: BorderRadius.circular(AppRadius.lg),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(AppRadius.lg),
                            borderSide: BorderSide(
                                color: AppColors.blue.withOpacity(0.55),
                                width: 1.2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(children: [
                        ghostBtn(Icons.copy_rounded, '复制', () {
                          HapticFeedback.selectionClick();
                          AppLog.instance.breadcrumb('复制种子');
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
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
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
        _toastError('Token 不能为空，粘贴官网生成的 Persistent API Token 再添加');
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
    HapticFeedback.selectionClick();
    AppLog.instance.breadcrumb('打开账户面板');
    // 打开面板触发一次刷新（审计 P1-9），静默失败只留过期标记。
    _refreshSub(quiet: true);
    // 面板局部状态：滚动阴影开关、估算说明展开（审计 P1-7/11）
    var scrolled = false;
    var showEstimate = false;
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
            // 刷新中：当前账号查询中，或任一账号摘要查询中（顺序查询）
            final refreshing = _loadingSub ||
                AccountManager.instance.accounts.any((a) =>
                    AccountStatusStore.instance.of(a.id)?.loading == true);
            // 历史统计小卡数据：今日张数 + 近 7 天迷你趋势（本机记录）
            final now = DateTime.now();
            final today = DateTime(now.year, now.month, now.day);
            final last7 = List<int>.generate(7, (i) {
              final day = today.subtract(Duration(days: 6 - i));
              return _records.where((e) {
                final d = DateTime.fromMillisecondsSinceEpoch(e.createdAt);
                return d.year == day.year &&
                    d.month == day.month &&
                    d.day == day.day;
              }).length;
            });
            final weekCount = last7.fold<int>(0, (a, b) => a + b);
            final weekMax = last7.fold<int>(1, (a, b) => b > a ? b : a);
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
                    // 审计 P0-5：实底 + 描边（同设置页 beta.9 做法），
                    // 身后生成图/看板娘/操作台文字不再透出
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.bg,
                        borderRadius: BorderRadius.circular(AppRadius.panel),
                        border: Border.all(color: AppColors.line),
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
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.panel),
                        // 标题区固定，内容区独立滚动；头底分隔 + 滚动轻阴影治硬切
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          Container(
                            padding: const EdgeInsets.fromLTRB(18, 16, 12, 12),
                            decoration: BoxDecoration(
                              color: AppColors.bg,
                              border: Border(
                                bottom: BorderSide(color: AppColors.separator),
                              ),
                            ),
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
                                        style: TextStyle(
                                            color: AppColors.ink2,
                                            fontSize: 12,
                                            height: 1.45)),
                                  ])),
                              const SizedBox(width: 8),
                              IconButton(
                                  style: IconButton.styleFrom(
                                      backgroundColor: AppColors.fillSolid,
                                      fixedSize: const Size(34, 34),
                                      minimumSize: const Size(34, 34),
                                      padding: EdgeInsets.zero),
                                  tooltip: refreshing ? '刷新中…' : '刷新订阅状态',
                                  // 刷新中禁用 + 旋转指示（审计 P1-9）
                                  onPressed: (refreshing || active == null)
                                      ? null
                                      : () => _refreshAllSubs(),
                                  icon: refreshing
                                      ? SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2, color: kBlue))
                                      : Icon(Icons.refresh,
                                          size: 17, color: kGray)),
                              const SizedBox(width: 6),
                              IconButton(
                                  style: IconButton.styleFrom(
                                      backgroundColor: AppColors.fillSolid,
                                      fixedSize: const Size(34, 34),
                                      minimumSize: const Size(34, 34),
                                      padding: EdgeInsets.zero),
                                  tooltip: '关闭',
                                  onPressed: () => Navigator.pop(sheetContext),
                                  icon: Icon(Icons.close,
                                      size: 17, color: kGray)),
                            ]),
                          ),
                          Flexible(
                            child: Stack(children: [
                              NotificationListener<ScrollNotification>(
                                onNotification: (n) {
                                  final v = n.metrics.pixels > 2;
                                  if (v != scrolled) {
                                    scrolled = v;
                                    setSheet(() {});
                                  }
                                  return false;
                                },
                                child: SingleChildScrollView(
                                  padding:
                                      const EdgeInsets.fromLTRB(18, 14, 18, 18),
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (AccountManager
                                            .instance.accounts.isNotEmpty) ...[
                                          // 面板模式：单账号只留添加入口+⋯，
                                          // 多账号才出列表（审计 P0-6）
                                          AccountSwitcher(
                                            panelMode: true,
                                            accounts: AccountManager
                                                .instance.accounts,
                                            activeId: AccountManager
                                                .instance.activeId,
                                            onSwitch: (id) async {
                                              // 点当前账号不切换/不全量刷新
                                              if (id ==
                                                  AccountManager
                                                      .instance.activeId) {
                                                return;
                                              }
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
                                              // 删光账号时无状态变更通知，手动重建面板
                                              setSheet(() {});
                                              _toast('已删除账号「${account.name}」');
                                            },
                                            onRename: (account, newName) async {
                                              await AccountManager.instance
                                                  .rename(account.id, newName);
                                              // 顶胶囊等处名字同步刷新
                                              if (mounted) setState(() {});
                                            },
                                            onRefreshAccount: (account) =>
                                                _refreshOneSub(account),
                                          ),
                                        ] else ...[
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
                                                  ? AppColors.red
                                                      .withOpacity(0.07)
                                                  : AppColors.cardSolid,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                      AppRadius.float),
                                              border: Border.all(
                                                  color: _subError != null
                                                      ? AppColors.red
                                                          .withOpacity(0.25)
                                                      : AppColors.line),
                                            ),
                                            child: _loadingSub
                                                ? Row(children: [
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
                                                    Icon(Icons.error_outline,
                                                        size: 18,
                                                        color: AppColors.red),
                                                    const SizedBox(width: 8),
                                                    Expanded(
                                                        child: Text(
                                                            _subError ??
                                                                '账户状态尚未查询',
                                                            style:
                                                                const TextStyle(
                                                                    fontSize:
                                                                        13,
                                                                    height:
                                                                        1.4))),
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
                                              color: AppColors.cardSolid,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                      AppRadius.float),
                                              border: Border.all(
                                                  color: AppColors.line),
                                              boxShadow: const [
                                                BoxShadow(
                                                    color: Color(0x0D000000),
                                                    blurRadius: 14,
                                                    offset: Offset(0, 2))
                                              ],
                                            ),
                                            child: Row(children: [
                                              Icon(Icons.auto_awesome,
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
                                                    Text('Anlas 余额',
                                                        style: TextStyle(
                                                            fontSize: 12,
                                                            color: kGray)),
                                                  ]),
                                              const Spacer(),
                                              // 约还能生几张直给数字（P1-6）：
                                              // 按当前参数单张成本估算，低时橙/红
                                              Builder(builder: (context) {
                                                final (q, a) =
                                                    _estimateImages(sub);
                                                final warn =
                                                    _quotaWarnColor(sub);
                                                return Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment.end,
                                                    children: [
                                                      Text('约还能生 ${q + a} 张',
                                                          style: TextStyle(
                                                              fontSize: 19,
                                                              height: 1.15,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w700,
                                                              letterSpacing:
                                                                  -0.4,
                                                              color: warn ??
                                                                  AppColors.ink,
                                                              fontFeatures: [
                                                                FontFeature
                                                                    .tabularFigures()
                                                              ])),
                                                      Text('按当前参数估算',
                                                          style: TextStyle(
                                                              fontSize: 12,
                                                              color: kGray)),
                                                    ]);
                                              }),
                                            ]),
                                          ),
                                          const SizedBox(height: 14),
                                          _quotaBar(
                                              'V5 常规额度（剩余）', sub.usagePercent,
                                              warnLow: true),
                                          const SizedBox(height: 10),
                                          // 额外额度 0% 是「未购买」常态，不警示；
                                          // 有余额且 <20% 才转橙（审计 P1-11）
                                          _quotaBar('V5 额外额度（剩余）',
                                              sub.purchasedPercent,
                                              warnLow:
                                                  sub.purchasedPercent > 0),
                                          const SizedBox(height: 10),
                                          Align(
                                            alignment: Alignment.centerLeft,
                                            child: Builder(builder: (context) {
                                              final (quotaImgs, anlasImgs) =
                                                  _estimateImages(sub);
                                              final total =
                                                  quotaImgs + anlasImgs;
                                              final refNote = _activeRefCount >
                                                      0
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
                                                    style: TextStyle(
                                                        color: kGray,
                                                        fontSize: 12,
                                                        height: 1.55),
                                                  ),
                                                  Text(
                                                    '${_quotaFullText(sub)} · 额外额度不自动恢复',
                                                    style: TextStyle(
                                                        color: kGray,
                                                        fontSize: 12,
                                                        height: 1.55),
                                                  ),
                                                  const SizedBox(height: 6),
                                                  // 总数已在上方 Anlas 卡直给，
                                                  // 这里只留拆分口径
                                                  Text(
                                                    '约还能生 $total 张 = 额度内 $quotaImgs 张 + Anlas 约 $anlasImgs 张（${_model.label} · $_width×$_height · $_steps 步$refNote）',
                                                    style: TextStyle(
                                                        color: kGray,
                                                        fontSize: 12,
                                                        height: 1.55),
                                                  ),
                                                  // 估算口径折叠，不常驻小字墙
                                                  InkWell(
                                                    onTap: () => setSheet(() =>
                                                        showEstimate =
                                                            !showEstimate),
                                                    child: Padding(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          vertical: 4),
                                                      child: Row(
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          children: [
                                                            Text('估算说明',
                                                                style: TextStyle(
                                                                    color:
                                                                        kBlue,
                                                                    fontSize:
                                                                        12)),
                                                            Icon(
                                                                showEstimate
                                                                    ? Icons
                                                                        .expand_less
                                                                    : Icons
                                                                        .expand_more,
                                                                size: 16,
                                                                color: kBlue),
                                                          ]),
                                                    ),
                                                  ),
                                                  if (showEstimate)
                                                    Text(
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
                                                '上次查询 ${_subUpdatedAt!.hour.toString().padLeft(2, '0')}:${_subUpdatedAt!.minute.toString().padLeft(2, '0')}:${_subUpdatedAt!.second.toString().padLeft(2, '0')}${refreshing ? ' · 刷新中…' : _subError != null ? ' · 刷新失败，显示的是旧数据' : ''}',
                                                style: TextStyle(
                                                    color: kGray, fontSize: 12),
                                              ),
                                            ),
                                          ],
                                        ],
                                        // 历史统计入口上移为额度区下方小卡（审计 P1-8），
                                        // 不再埋在滚动底部裸文字行
                                        const SizedBox(height: 14),
                                        Material(
                                          color: AppColors.cardSolid,
                                          borderRadius: BorderRadius.circular(
                                              AppRadius.float),
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(
                                                AppRadius.float),
                                            onTap: () {
                                              Navigator.pop(sheetContext);
                                              Navigator.push(
                                                this.context,
                                                MaterialPageRoute(
                                                  builder: (context) =>
                                                      StatsPage(
                                                    records: _records,
                                                    favoriteCount: _images
                                                        .where(
                                                            (e) => e.favorite)
                                                        .length,
                                                    imageCount: _images.length,
                                                  ),
                                                ),
                                              );
                                            },
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 16,
                                                      vertical: 12),
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                        AppRadius.float),
                                                border: Border.all(
                                                    color: AppColors.line),
                                              ),
                                              child: Row(children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                          '今日已生成 ${last7.last} 张',
                                                          style: TextStyle(
                                                              fontSize: 14.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                              color: AppColors
                                                                  .ink)),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                          '历史统计 · 近 7 天共 $weekCount 张',
                                                          style: TextStyle(
                                                              fontSize: 12,
                                                              color: kGray)),
                                                    ],
                                                  ),
                                                ),
                                                // 近 7 天迷你趋势，今天实蓝、往日浅蓝
                                                Row(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.end,
                                                  children: [
                                                    for (var i = 0; i < 7; i++)
                                                      Container(
                                                        width: 7,
                                                        height: 6 +
                                                            22 *
                                                                last7[i] /
                                                                weekMax,
                                                        margin: const EdgeInsets
                                                            .only(left: 3),
                                                        decoration:
                                                            BoxDecoration(
                                                          color: i == 6
                                                              ? kBlue
                                                              : kBlue
                                                                  .withOpacity(
                                                                      0.30),
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(
                                                                      AppRadius
                                                                          .pill),
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                                const SizedBox(width: 8),
                                                Icon(Icons.chevron_right,
                                                    size: 20, color: kGray),
                                              ]),
                                            ),
                                          ),
                                        ),
                                      ]),
                                ),
                              ),
                              // 滚动时头下轻阴影（审计 P1-7）
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: IgnorePointer(
                                  child: AnimatedOpacity(
                                    opacity: scrolled ? 1 : 0,
                                    duration: AppMotion.fast,
                                    child: Container(
                                      height: 10,
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Colors.black.withOpacity(0.10),
                                            Colors.black.withOpacity(0),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ]),
                          ),
                        ]),
                      ),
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

  /// 额度条：[warnLow] 且剩余 <20% 转橙标「偏低」、<5% 转红标「很低」
  /// （审计 P1-11 + P1-6）。估算算法不变，只改呈现，绝不用绿色。
  Widget _quotaBar(String label, double percent, {bool warnLow = false}) {
    final low = warnLow && percent < 20;
    final veryLow = warnLow && percent < 5;
    final barColor = veryLow
        ? AppColors.red
        : low
            ? AppColors.orange
            : kBlue;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(label,
            style: TextStyle(
                fontSize: 13.5, fontWeight: FontWeight.w600, color: kInk)),
        if (low) ...[
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: AppColors.warnBg,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Text(veryLow ? '很低' : '偏低',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: veryLow ? AppColors.red : AppColors.warnText)),
          ),
        ],
        const Spacer(),
        Text('${percent.toStringAsFixed(1)}%',
            style: TextStyle(
                fontSize: 15,
                color: barColor,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                fontFeatures: [FontFeature.tabularFigures()])),
      ]),
      const SizedBox(height: 9),
      LinearProgressIndicator(
        value: (percent / 100).clamp(0, 1),
        minHeight: 8,
        backgroundColor: AppColors.fill2,
        color: barColor,
        borderRadius: BorderRadius.circular(AppRadius.pill),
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
            borderRadius: BorderRadius.circular(AppRadius.panel),
            child: Container(
              decoration: BoxDecoration(
                // beta.9 设置审计 P0-1：面板实底，身后图片/看板娘不再透出干扰阅读
                color: AppColors.bg,
                borderRadius: BorderRadius.circular(AppRadius.panel),
                border: Border.all(color: AppColors.line),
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
                // 设置里「去灵感图库管理」直达（P1-11）：关设置面板后打开图库
                onOpenExplore: () {
                  Navigator.of(context).pop();
                  _openExplore();
                },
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

  void _openAiAssistant() {
    // 把主页当前提示词/参数带给助手，他说「改当前这组」时有底可改。
    String clip(String s) => s.length > 3000 ? s.substring(0, 3000) : s;
    final homeContext = [
      '模型 ${_model.id}，尺寸 $_width×$_height，步数 $_steps，CFG $_cfg，采样 $_sampler',
      if (_prompt.text.trim().isNotEmpty) '正面: ${clip(_prompt.text.trim())}',
      if (_uc.text.trim().isNotEmpty) '负面: ${clip(_uc.text.trim())}',
      if (_charPromptText.trim().isNotEmpty)
        '角色分栏: ${clip(_charPromptText.trim())}',
      if (_settings.aiLockFixedPrompt)
        '锁定固定正/负面已开启：用户固定的正面段与当前负面填入时保留不覆盖，'
            '卡片里不要重复或改写它们，只写其余构图与角色部分。',
      if (_img2img != null) '主页当前开着图生图（强度 ${_img2img!.strength}）。',
      if (_activeRefCount > 0) '主页当前开着 $_activeRefCount 张精确参考（每张另扣 5 Anlas）。',
    ].join('\n');
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AiAssistantPage(
        onApply: _applyAiCard,
        onLocatePrompt: _openPromptSheet,
        onApplyBatch: _applyAiBatch,
        homeContext: homeContext,
        currentWidth: _width,
        currentHeight: _height,
        baseBlockReason: _aiBaseBlockReason,
        quotaAvailable: _inQuota,
        anlasBalance: _sub?.anlas ?? -1,
        homeCostlyReason: _img2img != null
            ? '图生图'
            : _activeRefCount > 0
                ? '$_activeRefCount 张精确参考'
                : '',
        homeCostPerImage: _img2img != null
            ? (18 * _img2img!.strength).ceil().clamp(1, 99)
            : _activeRefCount * 5,
      ),
    ));
  }

  /// AI 助手卡片填入现有生成流程：Base→正面，负面→UC，角色→分栏。
  /// 锁定固定正/负面开启（默认）时：正面走固定段合并（固定段保留在最前，
  /// 只替换非固定部分），当前负面非空则原样保留、卡片负面不覆盖；
  /// 关闭时卡片是完整一组整组替换，负面/角色为空也清掉旧的防串图。
  /// nl 开关关时正面不带自然语言。生成仍是单张顺序走 _generate。
  /// AI 自动生图的基础门槛（模型/步数）：不满足禁止审核确认。
  /// 额度与参考图费用在审核页/整批生成时另行校验并明示，
  /// 精确参考每张 5 Anlas、图生图按强度扣，用户审核确认才扣。
  String get _aiBaseBlockReason {
    if (!_model.isV5) return '当前不是 V5 模型（${_model.label}）。';
    if (_steps > 28) return '当前步数 $_steps 超过免费上限 28。';
    return '';
  }

  /// AI 整批额度校验（审计 P1-4/P1-10）：按每卡实际落点尺寸
  /// （无尺寸保留当前尺寸，大尺寸不误判免费）算总消耗，
  /// 订阅有效且额度够整批才算免费可用。
  bool _aiQuotaAvailableFor(List<AiPromptCard> cards) {
    final sub = _sub;
    if (sub == null || !sub.active || !_model.isV5 || _steps > 28) {
      return false;
    }
    var need = 0.0;
    for (final c in cards) {
      final res = resolveAiResolution(
        requestedWidth: c.width,
        requestedHeight: c.height,
        currentWidth: _width,
        currentHeight: _height,
      );
      if (!quotaParamsEligible(
          isV5: true,
          width: res.width,
          height: res.height,
          steps: _steps,
          hasImg2img: false)) {
        return false;
      }
      need += quotaPerImageFor(res.width, res.height, _steps) *
          c.count.clamp(1, 50);
    }
    return sub.usagePercent + sub.purchasedPercent >= need * (1 - 1e-9);
  }

  /// 一批 AI 卡片另扣的 Anlas 合计（参考图计划优先，
  /// 没计划的卡沿用主页已开的图生图/精确参考）。
  int _aiPlanCost(List<AiPromptCard> cards) {
    var total = 0;
    for (final c in cards) {
      final per = c.referencePlan?.costPerImage ??
          (_img2img != null
              ? (18 * _img2img!.strength).ceil().clamp(1, 99)
              : _activeRefCount * 5);
      total += per * c.count.clamp(1, 50);
    }
    return total;
  }

  /// 填入一张 AI 卡片（含分辨率：只接受免费尺寸，超免费不改并返回提示）。
  String? _fillAiCard(AiPromptCard card) {
    final lock = _settings.aiLockFixedPrompt;
    final res = resolveAiResolution(
      requestedWidth: card.width,
      requestedHeight: card.height,
      currentWidth: _width,
      currentHeight: _height,
    );
    // 参考图计划：对话参考图走主页精确参考/图生图现有流程，
    // 替换主页当前参考设置；文件丢了的跳过并提示，不硬凑。
    String? refNote;
    final plan = card.referencePlan;
    if (plan != null && plan.refs.isNotEmpty) {
      final existing = [
        for (final r in plan.refs)
          if (File(r.path).existsSync()) r
      ];
      if (existing.isEmpty) {
        refNote = '参考图文件找不到了，已跳过参考图';
      } else if (plan.isImg2Img) {
        _img2img = Img2ImgConfig(
            path: existing.first.path, strength: plan.img2imgStrength);
        _preciseRefs.clear();
        refNote = '已按参考图「${existing.first.label}」开启图生图'
            '（每张约扣 ${plan.costPerImage} Anlas）';
      } else {
        _img2img = null;
        // AI 入口共用上限校验（审计 P1-5）：超限截断并明示。
        final limit = preciseRefLimit(_model.isV5);
        final kept = existing.take(limit).toList();
        final dropped = existing.length - kept.length;
        _preciseRefs
          ..clear()
          ..addAll([
            for (final r in kept)
              r.toPreciseRef(
                  typeOverride: card.referenceType,
                  strengthOverride: card.referenceStrength)
          ]);
        refNote = '已启用 ${kept.length} 张精确参考固定外貌'
            '（每张另扣 ${kept.length * 5} Anlas）'
            '${dropped > 0 ? '，超上限 $limit 张已截断 $dropped 张' : ''}';
      }
    }
    setState(() {
      if (res.applied) {
        _width = res.width;
        _height = res.height;
      }
      final fill = card.fillPromptFor(_settings.aiUseNl);
      if (fill.trim().isNotEmpty) {
        if (lock) {
          _applyExternalPrompt(fill);
        } else {
          _prompt.text = fill;
          _syncFixedHighlight();
        }
      }
      _uc.text = resolveAiNegative(
          current: _uc.text, incoming: card.negative, lockFixed: lock);
      _setCharacters(card.characters.isEmpty
          ? [CharSlotData()]
          : card.toCharSlots(_settings.aiUseNl));
      _slotStart = -1;
      _slotEnd = -1;
      _slotText = '';
      _syncSlotHighlight();
    });
    if (res.applied) _persistParams();
    _saveIndex();
    return [res.note, refNote].whereType<String>().join('；').isEmpty
        ? null
        : [res.note, refNote].whereType<String>().join('；');
  }

  void _applyAiCard(AiPromptCard card, bool generate) {
    final cost = _aiPlanCost([card.copyWithCount(1)]);
    final note = _fillAiCard(card);
    if (generate && cost > 0 && _sub != null && cost > _sub!.anlas) {
      _toast('已填入，但 Anlas 余额 ${_sub!.anlas} 不够参考图费用 $cost，未生成');
      return;
    }
    if (note != null) {
      _toast(note);
    } else {
      _toast(generate ? '已填入，开始生成' : '已填入提示词');
    }
    if (generate) _generate();
  }

  /// 审核通过的 AI 整批生图：逐卡填入、单张顺序生成（每卡 count 张
  /// 走 _generate 的顺序批量，卡与卡之间等上一卡全部完成），绝不并发。
  /// 生成中途取消/失败则停整批，不再继续后面的卡。
  Future<void> _applyAiBatch(List<AiPromptCard> cards) async {
    if (cards.isEmpty) return;
    if (_generating || _genStarting) {
      _toast('生成中，已忽略本次 AI 批量（顺序单图，防并发扣费）');
      return;
    }
    // 审核页已校验过，这里再兜底：基础门槛、免费额度（图生图
    // 计划除外）、参考图 Anlas 余额，任一不过都不出图。
    final reason = _aiBaseBlockReason;
    if (reason.isNotEmpty) {
      _toast('不能按计划生成：$reason');
      return;
    }
    final usesImg2Img = cards.any((c) => c.referencePlan?.isImg2Img ?? false);
    if (!usesImg2Img && !_aiQuotaAvailableFor(cards)) {
      _toast('不能免费生成：V5 额度不足整批、尺寸超额度上限或还没读到额度');
      return;
    }
    final cost = _aiPlanCost(cards);
    if (cost > 0 && (_sub == null || cost > _sub!.anlas)) {
      _toast('Anlas 余额不足参考图费用 $cost，未生成');
      return;
    }
    final total = aiPlanTotal(cards);
    _toast(
        cost > 0 ? '审核通过，顺序生成 $total 张（另扣 $cost Anlas）' : '审核通过，顺序生成 $total 张');
    for (final card in cards) {
      if (_batchCancel && _generating) break;
      final note = _fillAiCard(card);
      if (note != null) _toast(note);
      final before = _images.length;
      await _generate(batch: card.count.clamp(1, 50));
      // 取消或失败（没出满这卡的张数）就停整批，不继续后面的卡。
      if (_batchCancel || _images.length - before < card.count) break;
    }
  }

  void _openPresets() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => PresetsPage(
          currentPrompt: _prompt.text,
          currentUc: _uc.text,
          currentChar: _charPromptText,
          currentCharacters: _charData,
          currentParams: {
            'model': _model.id,
            'width': _width,
            'height': _height,
            'steps': _steps,
            'cfg': _cfg,
            'sampler': _sampler,
            'quality': _quality,
            'ucPreset': _ucPreset,
            'charAutoPosition': _settings.charAutoPosition,
          },
          codexEntries: CodexManager.instance.entries,
          onApply: (rawPreset) {
            // 参数 clamp/白名单（P1-10）：导入预设的离谱参数不原样发送。
            final (preset, fixNotes) = sanitizePresetParams(rawPreset,
                modelIds: kModels.map((m) => m.id).toList());
            setState(() {
              _applyExternalPrompt(preset.prompt);
              _uc.text = preset.uc;
              // 多角色数组全量恢复；旧预设只有 charPrompt 才单栏迁移。
              _setCharacters(preset.characters.isNotEmpty
                  ? preset.characters.map((c) => c.copy()).toList()
                  : migrateLegacyChar(preset.charPrompt));
              if (preset.ucPreset != null) _ucPreset = preset.ucPreset!;
              if (preset.charAutoPosition != null) {
                _settings.charAutoPosition = preset.charAutoPosition!;
                SettingsStore.instance.save();
              }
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
            final refNote = _applyModelRefLimits(_model);
            if (refNote != null && mounted) setState(() {});
            _toast('已应用预设「${preset.name}」'
                '${fixNotes.isEmpty ? '' : '；参数已修正：${fixNotes.join('、')}'}'
                '${refNote != null ? '；$refNote' : ''}');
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

  /// 固定段按内容重新定位；同文本多处时锚到离原位置最近的一处，
  /// 不盲取首个匹配（P1-3）。找不到的保留文本待填入时恢复。
  void _relocateFixed() {
    _fixedSegs = _fixedSegs.map((e) {
      if (e.start >= 0 &&
          e.end <= _prompt.text.length &&
          _prompt.text.substring(e.start, e.end) == e.text) return e;
      var best = -1;
      var from = 0;
      while (true) {
        final idx = _prompt.text.indexOf(e.text, from);
        if (idx < 0) break;
        if (best < 0 ||
            (e.start >= 0 && (idx - e.start).abs() < (best - e.start).abs())) {
          best = idx;
        }
        from = idx + 1;
      }
      if (best >= 0) {
        return (start: best, end: best + e.text.length, text: e.text);
      }
      return (start: -1, end: -1, text: e.text);
    }).toList();
  }

  /// 外部填入（图库一键/预设）：固定段保留在最前，只替换非固定部分。
  /// 去重按顶层分段整段相等（P1-3），不做子串删除误删正文。
  String _mergeFixed(String incoming) {
    // 关闭框选模式后固定段仍生效，只有取消固定才解除
    if (_fixedSegs.isEmpty) return incoming;
    final (merged, kept) =
        mergeFixedSegments(_fixedSegs.map((e) => e.text).toList(), incoming);
    // 更新固定段区间（与实际保留的固定段对齐）
    var pos = 0;
    _fixedSegs = kept.map((text) {
      final r = (start: pos, end: pos + text.length, text: text);
      pos += text.length + 2;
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
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(
              color: on ? color.withOpacity(0.45) : Colors.transparent,
              width: 0.5),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12.5, color: on ? color : AppColors.ink3),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 12,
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
    _relocateFixed();
    // 防重叠（P1-3）：与现有固定段区间相交，或内容互为子串/子标签，
    // 都拒绝，避免合并时同一内容在最前拼两遍。
    final rangeOverlap =
        _fixedSegs.any((e) => e.start >= 0 && start < e.end && end > e.start);
    if (rangeOverlap ||
        fixedSegmentsOverlap(_fixedSegs.map((e) => e.text).toList(), text)) {
      _toast('与已有固定段重叠，未重复固定');
      return;
    }
    final idx = _prompt.text.indexOf(text, start);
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
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.panel)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 36),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Icon(Icons.push_pin_rounded, size: 16, color: AppColors.pink),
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
                  decoration: BoxDecoration(
                      color: AppColors.fill, shape: BoxShape.circle),
                  child: Icon(Icons.close, size: 15, color: kGray),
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
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    borderSide: BorderSide.none),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    borderSide: BorderSide(color: AppColors.pink, width: 1)),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: Text('图库填入/预设不会覆盖固定段；关闭框选模式仍生效',
                  style: TextStyle(fontSize: 12, color: kGray)),
            ),
            const SizedBox(height: 14),
            Row(children: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, '__unfix__'),
                style: TextButton.styleFrom(
                    foregroundColor: AppColors.pink,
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
                      borderRadius: BorderRadius.circular(AppRadius.pill)),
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
    var note = '';
    setSheet(() {
      if (result == '__unfix__') {
        _fixedSegs.removeAt(i);
      } else if (result.isNotEmpty && result != seg.text) {
        _relocateFixed();
        final cur = _fixedSegs[i];
        if (cur.start < 0) {
          // 段已不在正文：只取消固定，不预埋新文本等下次填入
          // 「复活」拼回最前（P1-3）。
          _fixedSegs.removeAt(i);
          note = '该固定段已不在正文中，已取消固定';
        } else if (fixedSegmentsOverlap(
            [
              for (var k = 0; k < _fixedSegs.length; k++)
                if (k != i) _fixedSegs[k].text
            ],
            result)) {
          note = '与已有固定段重叠，未保存';
        } else {
          _prompt.text = _prompt.text.substring(0, cur.start) +
              result +
              _prompt.text.substring(cur.end);
          _fixedSegs[i] = (
            start: cur.start,
            end: cur.start + result.length,
            text: result
          );
        }
      }
      _syncFixedHighlight();
      _relocateSlot();
      _syncSlotHighlight();
    });
    if (note.isNotEmpty) _toast(note);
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
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.float)),
          title: const Text('这个画师测过啦'),
          content: Text('$artist 已生成过 $tested 次，重复测试会消耗额度。\n还要填入替换位再测吗？'),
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
      backgroundColor: AppColors.cardSolid,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadius.sheet))),
      builder: (sheetCtx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.7),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
              child: Row(children: [
                Text('已测画师',
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: kInk)),
                const SizedBox(width: 8),
                Text('${rows.length} 位 · 生成历史自动检测',
                    style: TextStyle(fontSize: 12, color: kGray)),
                const Spacer(),
                IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(sheetCtx),
                    icon: Icon(Icons.close, color: kGray)),
              ]),
            ),
            if (rows.isEmpty)
              Padding(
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
                      Icon(Icons.check_circle_outline, size: 16, color: kBlue),
                      const SizedBox(width: 9),
                      Expanded(
                          child: Text(names[rows[i].key] ?? rows[i].key,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 13.5, color: kInk))),
                      Text('已测 ×${rows[i].value}',
                          style: TextStyle(
                              fontSize: 12, color: AppColors.warnText)),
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
              color: AppColors.frosted,
              borderRadius: BorderRadius.circular(AppRadius.panel),
              boxShadow: AppShadow.sheet,
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
                child: Row(children: [
                  Text('画师托盘',
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: kInk)),
                  const SizedBox(width: 8),
                  Text('${items.length} 位',
                      style: TextStyle(fontSize: 12, color: kGray)),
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
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(ctx),
                    icon: Icon(Icons.close, color: kGray),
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
                        style: TextStyle(fontSize: 12, color: kGray)),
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
                Padding(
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
                            padding: const EdgeInsets.all(AppSpace.gap),
                            decoration: BoxDecoration(
                              color: active
                                  ? kBlue.withOpacity(0.08)
                                  : AppColors.fill,
                              borderRadius: BorderRadius.circular(AppRadius.xl),
                              border: Border.all(
                                  color: active
                                      ? kBlue.withOpacity(0.35)
                                      : Colors.transparent),
                            ),
                            child: Row(children: [
                              ClipRRect(
                                borderRadius:
                                    BorderRadius.circular(AppRadius.chip),
                                child: it.previewUrl.isEmpty
                                    ? Container(
                                        width: 46,
                                        height: 46,
                                        color: AppColors.fillSolid,
                                        child: Icon(Icons.palette_outlined,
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
                                            child: Icon(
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
                                          style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: kInk)),
                                      Text(
                                          '${it.source == 'danbooru' ? 'Danbooru' : 'Gelbooru'}${it.postId > 0 ? ' · #${it.postId}' : ''}${active ? ' · 当前测试中' : ''}${_testedCountOf(it.name) > 0 ? ' · 已测 ×${_testedCountOf(it.name)}' : ''}',
                                          style: TextStyle(
                                              fontSize: 12,
                                              color: _testedCountOf(it.name) > 0
                                                  ? AppColors.warnText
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
                                icon: Icon(Icons.close, size: 17, color: kGray),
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
        // 探索入口共用上限校验（审计 P1-5），不再绕过面板上限。
        if (_preciseRefs.length >= preciseRefLimit(_model.isV5)) {
          setState(() => _exploreVisible = false);
          _toast('精确参考已达上限 ${preciseRefLimit(_model.isV5)} 张，先删一张再加入');
          _openPrecisePanel();
          return;
        }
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
        _bumpGallery();
        _current = _images.length - 1;
      });
      await _saveIndex();
      _toast(meta.isEmpty ? '已导入图片（无元数据）' : '已导入并解析 NovelAI 元数据');
      return true;
    } catch (e) {
      _toastError('导入失败：$e，换一张带元数据的图再试');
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

  Widget _buildGalleryPage(int rev) {
    return GalleryPage(
      key: _galleryKey,
      revision: rev,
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
          _setCharacters(img.characters.isNotEmpty
              ? img.characters
              : migrateLegacyChar(img.charPrompt));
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
      onFavoriteChanged: () {
        _saveIndexDebounced();
        if (mounted) setState(() {});
      },
      onReuse: (img) {
        setState(() {
          _galleryVisible = false;
          _prompt.text = img.prompt;
          _uc.text = img.uc;
          _setCharacters(img.characters.isNotEmpty
              ? img.characters
              : migrateLegacyChar(img.charPrompt));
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
  }

  void _openGallery() {
    // 保活：首次建页后常驻，之后只显隐，筛选/滚动/多选状态全保留不重载；
    // 打开时 bump 一次确保计数/新图/画师分页都是最新
    _galleryBuilt = true;
    _bumpGallery();
    setState(() => _galleryVisible = true);
  }

  /// 角色位置九宫格（beta.3 打磨）：标题行+坐标胶囊、格名常驻、
  /// 选中格蓝边浅底+编号徽章，其他角色紫点在右上，底部图例+居中。
  /// 自由坐标（旧数据 x=0.4）高亮最近格并注明，不改坐标本身。
  Widget _charPositionPanel(
      _CharEditor e, int charIx, void Function(void Function()) setSheet) {
    const pts = [0.25, 0.5, 0.75];
    final selected = nearestGridIndex(e.x, e.y);
    final exact = e.x == pts[selected % 3] && e.y == pts[selected ~/ 3];
    final centered = e.x == 0.5 && e.y == 0.5;
    return Container(
      padding: const EdgeInsets.all(AppSpace.cardPad),
      decoration: BoxDecoration(
        color: AppColors.fillSolid,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: SingleChildScrollView(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${e.displayName(charIx)} · 画面位置',
                        style: const TextStyle(
                            fontSize: 13.5, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(
                        _settings.charAutoPosition
                            ? '位置由 AI 决定，不发送手动坐标'
                            : '多角色时生效，点格子调整站位',
                        style: TextStyle(fontSize: 11.5, color: kGray)),
                  ]),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.blueTint,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text(
                  _settings.charAutoPosition
                      ? 'AI 决定'
                      : exact
                          ? '${kGridLabels[selected]} · ${e.x}, ${e.y}'
                          : '自由坐标 ${e.x}, ${e.y}',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: kBlueDark)),
            ),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('位置由 AI 决定',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
                    Text('开启时忽略下方手动九宫格',
                        style: TextStyle(fontSize: 11.5, color: kGray)),
                  ]),
            ),
            IosSwitch(
              compact: true,
              value: _settings.charAutoPosition,
              onChanged: (v) {
                setSheet(() => _settings.charAutoPosition = v);
                SettingsStore.instance.save();
              },
            ),
          ]),
          const SizedBox(height: 12),
          IgnorePointer(
            ignoring: _settings.charAutoPosition,
            child: Opacity(
              opacity: _settings.charAutoPosition ? 0.38 : 1,
              child: Center(
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(maxWidth: 252, maxHeight: 252),
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: GridView.count(
                      crossAxisCount: 3,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                      physics: const NeverScrollableScrollPhysics(),
                      children: [
                        for (var i = 0; i < 9; i++)
                          GestureDetector(
                            onTap: () => setSheet(() {
                              e.x = pts[i % 3];
                              e.y = pts[i ~/ 3];
                              _saveIndex();
                            }),
                            child: Container(
                              decoration: BoxDecoration(
                                color: i == selected
                                    ? AppColors.blueTint
                                    : AppColors.cardSolid,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.md),
                                border: Border.all(
                                  color: i == selected
                                      ? kBlue
                                      : AppColors.separator,
                                  width: i == selected ? 2 : 1,
                                ),
                              ),
                              child: Stack(children: [
                                Center(
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.person,
                                            size: i == selected ? 24 : 19,
                                            color:
                                                i == selected ? kBlue : kGray),
                                        const SizedBox(height: 2),
                                        Text(kGridLabels[i],
                                            style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: i == selected
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                                color: i == selected
                                                    ? kBlueDark
                                                    : kGray)),
                                      ]),
                                ),
                                if (i == selected)
                                  Positioned(
                                    top: 4,
                                    left: 4,
                                    child: Container(
                                      width: 16,
                                      height: 16,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: kBlue,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Text('${charIx + 1}',
                                          style: const TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w800,
                                              color: Colors.white)),
                                    ),
                                  ),
                                // 其他角色的位置点（编号小圆点，停用变灰）
                                Positioned(
                                  right: 4,
                                  top: 4,
                                  child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        for (var j = 0; j < _chars.length; j++)
                                          if (j != charIx &&
                                              nearestGridIndex(_chars[j].x,
                                                      _chars[j].y) ==
                                                  i)
                                            Container(
                                              width: 15,
                                              height: 15,
                                              margin: const EdgeInsets.only(
                                                  left: 3),
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                color: _chars[j].enabled
                                                    ? AppColors.purple
                                                    : AppColors.ink3,
                                                shape: BoxShape.circle,
                                              ),
                                              child: Text('${j + 1}',
                                                  style: const TextStyle(
                                                      fontSize: 9.5,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: Colors.white)),
                                            ),
                                      ]),
                                ),
                              ]),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                  color: AppColors.purple, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text('其他角色', style: TextStyle(fontSize: 11.5, color: kGray)),
            const SizedBox(width: 12),
            Text('顺序即站位', style: TextStyle(fontSize: 11.5, color: kGray)),
            const Spacer(),
            if (!exact)
              Text('点格可对齐坐标',
                  style: TextStyle(fontSize: 11.5, color: kBlueDark)),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: centered
                  ? null
                  : () => setSheet(() {
                        e.x = 0.5;
                        e.y = 0.5;
                        _saveIndex();
                      }),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: centered ? AppColors.fill : AppColors.cardSolid,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(color: AppColors.separator),
                ),
                child: Text(centered ? '已居中' : '居中',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: centered ? AppColors.ink3 : kBlueDark)),
              ),
            ),
          ]),
        ]),
      ),
    );
  }

  void _openPromptSheet() {
    var tab = 0; // 0 正面 1 负面 2 角色 3 参数
    var charIx = 0; // 当前角色分栏
    var charSub = 0; // 0 正面 1 负面 2 位置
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
    // v0.8.60 补全性能状态：防抖定时器/代次（取消过期查询）、
    // 结果 LRU 缓存、排序记忆化
    Timer? dictTimer;
    var dictGen = 0;
    var dictVersion = 0;
    final dictCache = CompletionCache<(List<TagItem>, Map<int, int>)>(24);
    var rankKey = '';
    var cachedSuggestions = const <TagItem>[];
    var cachedCounts = const <int, int>{};
    var writtenKey = '';
    var cachedWritten = const <String>[];
    // 审计 P0+P1：每字段撤销栈、编辑区滚动（跳顶/底）、参数折叠、
    // 打开时指纹（关闭时内容变了才存自动快照）
    final undoStacks = <HighlightController, PromptUndoStack>{};
    final lastTexts = <HighlightController, String>{};
    final editorScroll = ScrollController();
    var paramsMoreExpanded = false;
    final openFingerprint = _currentSnapshot('').fingerprint;
    // beta.1: 面板打开时按正面内容定高，编辑中不再随内容变（防视觉重排）
    final _openLines = '\n'.allMatches(_prompt.text).length +
        (_prompt.text.length / 34).ceil();
    final fixedFactor =
        (0.55 + max(0, _openLines - 4) * 0.018).clamp(0.55, 0.85);
    PromptUndoStack stackFor(HighlightController c) =>
        undoStacks.putIfAbsent(c, PromptUndoStack.new);

    HighlightController controllerFor(int t) {
      if (t == 0) return _prompt;
      if (t == 1 || _chars.isEmpty) return _uc;
      final e = _chars[charIx.clamp(0, _chars.length - 1)];
      return charSub == 1 ? e.neg : e.pos;
    }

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
            // 同步各字段上次文本，供 onChanged 记撤销步（变更前全文）
            for (final c in [
              _prompt,
              _uc,
              for (final e in _chars) ...[e.pos, e.neg],
            ]) {
              lastTexts[c] = c.text;
            }
            // beta.1: 定高（打开时算好），编辑中不随内容变
            final factor = fixedFactor;
            // beta.8：键盘弹出时面板只占键盘上方空间，不再按整屏定高
            // 被顶出屏幕（补全遮满、编辑标签看不见的根因）
            final sheetHeight = promptSheetHeight(
              screenHeight: media.size.height,
              keyboardHeight: keyboard,
              topPadding: media.padding.top,
              factor: factor,
            );

            // 补全：当前段走壳感知分段（P1-1/P1-2），权重组内子段
            // 只查内层名字，插入保留 1::artist: 外壳并吞光标后词尾；
            // 强制分类只出该类候选
            final text = controller.text;
            final sel = controller.selection;
            final cursor = sel.isValid ? sel.baseOffset : text.length;
            final compCtx = completionContextAt(text, cursor);
            final segment = compCtx.query;
            final forcedCategory = compCtx.forcedCategory;
            // 已写标签与上下文（联想/历史/意图用）：顶层分段+剥壳，
            // 权重组内子标签逐个展开，不漏 blush:: 半截。
            // 已写标签解析记忆化：全文/当前段没变不重复 split+解析
            final wKey = '$segment\u0000$text';
            if (wKey != writtenKey) {
              writtenKey = wKey;
              cachedWritten = writtenCompletionTags(text, exclude: segment);
            }
            final writtenTags = cachedWritten;
            final writtenSet = writtenTags.toSet();
            // 固定标签/画师测试模式下抑制补全，避免框选时误触发遮挡
            final showCompletion = shouldShowCompletion(
              completionEnabled: _settings.completionEnabled,
              tab: tab,
              charSub: charSub,
              fixedMode: _fixedMode,
              artistTestMode: _artistTestMode,
              armed: completionArmed,
              dismissed: completionDismissed,
              segment: segment,
            );
            // v0.8.60 补全性能：防抖+过期取消+LRU缓存+变体合并单查+
            // ECDICT/COUNT 早停+排序结果记忆化。精简词库即时显示，
            // 完整词库防抖 90ms 后查（连续输入只查最后一键，
            // 旧实现每键立刻发 5-7 条 SQL 在 sqflite 队列里排队）。
            final effectiveCategory = forcedCategory ?? category;
            final src = _settings.dictSource;
            final wantFfdkj =
                src != 'amenorira' && DictManager.instance.downloaded;
            final wantAme =
                src != 'ffdkj' && AmenoriraManager.instance.downloaded;
            final wantEcdict = EcdictManager.instance.downloaded;
            final queryKey =
                '$segment|$src|${forcedCategory ?? -1}|$wantAme|$wantFfdkj|'
                '$wantEcdict|${PinyinDataManager.instance.downloaded}';
            if (showCompletion &&
                (wantFfdkj || wantAme || wantEcdict) &&
                dictQuery != queryKey) {
              dictQuery = queryKey;
              final cached = dictCache.get(queryKey);
              if (cached != null) {
                // 退格/重打命中缓存：零 SQL 直接出结果
                dictSuggestions = cached.$1;
                dictCounts = cached.$2;
                dictVersion++;
              } else {
                final gen = ++dictGen;
                dictTimer?.cancel();
                dictTimer = Timer(const Duration(milliseconds: 90), () async {
                  if (gen != dictGen || dictQuery != queryKey) return;
                  bool stale() => gen != dictGen || dictQuery != queryKey;
                  try {
                    // 同音/双拼只算一次，与原词合并成一条 SQL 扫一遍
                    final homo = wantAme ? _homophonePinyin(segment) : null;
                    final shuang = wantAme ? decodeShuangpin(segment) : null;
                    final variants = <String>[
                      segment,
                      if (homo != null) homo,
                      if (shuang != null && shuang != homo) shuang,
                    ];
                    // 全量候选池：主源各取 800（按热度）；artist: 等
                    // 强制分类直接下推 SQL，不再取全分类再本地过滤
                    final results = await Future.wait<dynamic>([
                      if (wantAme)
                        AmenoriraManager.instance
                            .searchMulti(variants, forcedCategory, limit: 800),
                      if (wantFfdkj)
                        DictManager.instance
                            .searchMulti([segment], forcedCategory, limit: 800),
                    ]);
                    if (stale()) return; // 输入已变，丢弃旧结果
                    final merged = <String, TagItem>{};
                    for (final r in results) {
                      if (r is List<TagItem>) {
                        for (final t in r) {
                          merged.putIfAbsent(t.en, () => t);
                        }
                      }
                    }
                    // ECDICT 早停：主源候选已充足时不跑 40 万行释义反查，
                    // 它只是替补；候选稀少/无主源时才查，质量不退步
                    if (wantEcdict && merged.length < 60) {
                      final ec = await EcdictManager.instance
                          .search(segment, limit: 20);
                      if (stale()) return;
                      for (final t in ec) {
                        merged.putIfAbsent(t.en, () => t);
                      }
                    }
                    // COUNT 早停：单主源、未截断（<800）、无强制分类时
                    // 候选池即全量，分类数由池内统计，省一次全表 COUNT；
                    // 截断/双源/强制分类仍走全量 COUNT 保证数字准
                    var counts = <int, int>{};
                    final truncated = results
                        .any((r) => r is List<TagItem> && r.length >= 800);
                    final singleMain = wantAme ^ wantFfdkj;
                    if (!singleMain || truncated || forcedCategory != null) {
                      if (wantAme) {
                        counts = await AmenoriraManager.instance
                            .categoryCountsMulti(variants);
                      } else if (wantFfdkj) {
                        counts = await DictManager.instance
                            .categoryCountsMulti([segment]);
                      }
                      if (stale()) return;
                    }
                    final sugg = merged.values.toList();
                    dictCache.put(queryKey, (sugg, counts));
                    dictSuggestions = sugg;
                    dictCounts = counts;
                    dictVersion++;
                    if (sheetContext.mounted) setSheet(() {});
                  } catch (e) {
                    AppLog.instance.warn('补全', '词库查询失败：$e');
                  }
                });
              }
            }
            if (!showCompletion) {
              dictTimer?.cancel();
              dictGen++;
              if (dictQuery.isNotEmpty || dictSuggestions.isNotEmpty) {
                dictQuery = '';
                dictSuggestions = [];
                dictCounts = {};
                dictVersion++;
              }
            }
            // 排序记忆化：输入/分类/词库结果/上下文都没变时（下滑分页、
            // 悬浮窗拖动、键盘升降等重建）直接复用，不重跑
            // 精简搜索+法典+联想+容错+全量排序
            final rankMemoKey = showCompletion
                ? '$segment|${effectiveCategory ?? -1}|$dictVersion|'
                    '${writtenTags.join('\u0001')}|${_settings.codexEnabled}'
                : '';
            final List<TagItem> suggestions;
            final Map<int, int> counts;
            if (!showCompletion) {
              suggestions = const <TagItem>[];
              counts = const <int, int>{};
            } else if (rankMemoKey == rankKey) {
              suggestions = cachedSuggestions;
              counts = cachedCounts;
            } else {
              rankKey = rankMemoKey;
              final mergedAll = <String, TagItem>{};
              for (final t in searchTags(segment, null)) {
                mergedAll[t.en] = t;
              }
              for (final t in dictSuggestions) {
                mergedAll.putIfAbsent(t.en, () => t);
              }
              if (_settings.codexEnabled) {
                for (final t in CodexManager.instance.searchAsTags(segment)) {
                  mergedAll.putIfAbsent('法典:${t.cn}', () => t);
                }
              }
              for (final t
                  in associationSuggestions(writtenTags, segment, writtenSet)) {
                mergedAll.putIfAbsent(t.en, () => t);
              }
              for (final t in fuzzyLiteSearch(segment)) {
                mergedAll.putIfAbsent(t.en, () => t);
              }
              // 分类计数：词库全量 COUNT 为准，候选池只补大不缩小
              final c = <int, int>{...dictCounts};
              final poolCounts = <int, int>{};
              for (final t in mergedAll.values) {
                poolCounts[t.category] = (poolCounts[t.category] ?? 0) + 1;
              }
              poolCounts.forEach((k, v) {
                if (v > (c[k] ?? 0)) c[k] = v;
              });
              counts = c;
              suggestions = rankSuggestions(
                  mergedAll.values
                      .where((t) =>
                          effectiveCategory == null ||
                          t.category == effectiveCategory)
                      .toList(),
                  segment,
                  writtenTags,
                  writtenSet);
              cachedSuggestions = suggestions;
              cachedCounts = counts;
            }
            final showCompletionLayer = showCompletion;
            // 输入/分类变化时分页重置回首屏
            final curPageKey = '$segment|${effectiveCategory ?? -1}';
            if (curPageKey != pageKey) {
              pageKey = curPageKey;
              visibleCount = 40;
            }
            final visibleSuggestions = suggestions.take(visibleCount).toList();
            // 卡片式补全双列；首屏行数按面板高度预算封顶（beta.4）：
            // 补全流式占位后编辑区至少留约 6 行，光标行不被遮挡，
            // 多余候选在补全内下滑分页。chrome 估算：页签头 62 +
            // 生成行 70 + 模式行/角色卡（工具菜单并入页签头，beta.7 不占行）。
            final completionRows = completionVisibleRows(
              sheetHeight: sheetHeight,
              chromeHeight: 62 +
                  70 +
                  (tab == 0
                      ? 44
                      : tab == 2
                          ? 118
                          : 0),
              suggestionCount: _settings.suggestionCount,
              suggestionTotal: visibleSuggestions.length,
              // 键盘时编辑区保底约 4 行（光标行+上下文），补全最多 2 行
              editorMinHeight: keyboard > 0 ? 108 : 132,
              keyboardOpen: keyboard > 0,
            );
            final completionListHeight = completionRows * 62.0 + 8;

            void insertTag(TagItem t) {
              final base = t.category == 1
                  ? 'artist:${t.en}'
                  : t.en; // 不自动加空格，粘连只检测提示、手动修复
              // 保留权重+前缀外壳并吞光标后词尾（P1-1/P1-2）：
              // 1::artist:旧 换词后仍是 1::artist:新::，中段插入
              // blu|sh 选 blush 不再残留 sh 碎片。
              final built = applyCompletionInsert(text, cursor, base);
              stackFor(controller).record(controller.text,
                  nowMs: DateTime.now().millisecondsSinceEpoch, force: true);
              controller.value = TextEditingValue(
                text: built.$1,
                selection: TextSelection.collapsed(offset: built.$2),
              );
              CompletionHistory.instance.record(t.en, writtenTags);
              setSheet(() => category = null);
              _saveIndex();
            }

            void insertMulti() {
              if (multiSelect.isEmpty) return;
              final picked =
                  suggestions.where((t) => multiSelect.contains(t.en)).toList();
              // 多选：首个词承接已有外壳（1::artist:），其余各自带分类前缀
              final tagPrefix = RegExp(r'([A-Za-z]+:)$')
                      .firstMatch(compCtx.prefix)
                      ?.group(1) ??
                  '';
              final parts = picked
                  .map((t) => t.category == 1
                      ? 'artist:${t.en}'
                      : (tagPrefix.isNotEmpty && tagPrefix != 'artist:'
                          ? '$tagPrefix${t.en}'
                          : t.en))
                  .join(', ');
              final built = applyCompletionInsert(text, cursor, parts);
              stackFor(controller).record(controller.text,
                  nowMs: DateTime.now().millisecondsSinceEpoch, force: true);
              controller.value = TextEditingValue(
                text: built.$1,
                selection: TextSelection.collapsed(offset: built.$2),
              );
              for (final t in picked) {
                CompletionHistory.instance.record(t.en, writtenTags);
              }
              setSheet(() => multiSelect = {});
              _saveIndex();
            }

            // ---- 审计 P0+P1 工具：撤销/查找/格式化/检查/历史 ----
            String fieldLabel() => tab == 0
                ? '正面'
                : tab == 1 || _chars.isEmpty
                    ? '负面'
                    : '${_chars[charIx.clamp(0, _chars.length - 1)].displayName(charIx.clamp(0, _chars.length - 1))}${charSub == 1 ? '负面' : '正面'}';

            void applyText(HighlightController c, String newText,
                {int? cursor}) {
              if (c.text == newText) return;
              stackFor(c).record(c.text,
                  nowMs: DateTime.now().millisecondsSinceEpoch, force: true);
              c.value = TextEditingValue(
                text: newText,
                selection: TextSelection.collapsed(
                    offset:
                        (cursor ?? newText.length).clamp(0, newText.length)),
              );
              completionArmed = false;
              _saveIndex();
              setSheet(() {});
            }

            void jumpEditor(bool top) {
              final c = controllerFor(tab);
              c.selection =
                  TextSelection.collapsed(offset: top ? 0 : c.text.length);
              if (editorScroll.hasClients) {
                editorScroll.animateTo(
                    top ? 0 : editorScroll.position.maxScrollExtent,
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOut);
              }
              setSheet(() {});
            }

            Future<void> showFormatPreview() async {
              final c = controllerFor(tab);
              final result = formatPrompt(c.text);
              if (result.text == c.text) {
                _toast('已是整齐格式，无需格式化');
                return;
              }
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text('格式化${fieldLabel()}（预览）'),
                  content: SizedBox(
                    width: double.maxFinite,
                    child: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                                '将去掉 ${result.removedDuplicates} 个重复标签、${result.removedEmpty} 个空段，逗号空格统一。权重组内部不动，画师名不自动补空格。',
                                style: TextStyle(
                                    fontSize: 12.5,
                                    color: kGray,
                                    height: 1.45)),
                            const SizedBox(height: 10),
                            const Text('格式化后',
                                style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700)),
                            const SizedBox(height: 5),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.fillSolid,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.md),
                              ),
                              child: SelectableText(result.text,
                                  style: const TextStyle(
                                      fontSize: 12.5, height: 1.55)),
                            ),
                          ]),
                    ),
                  ),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('取消')),
                    FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: kBlue),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('应用')),
                  ],
                ),
              );
              if (ok == true) {
                _pushPromptSnapshot('格式化前');
                applyText(c, result.text);
                _toast('已格式化，可撤销');
              }
            }

            Future<void> showIssues() async {
              final c = controllerFor(tab);
              final issues = promptIssues(c.text);
              final glued = findGluedArtists(c.text);
              await showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text('${fieldLabel()}标签检查'),
                  content: SingleChildScrollView(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (issues.isEmpty && glued.isEmpty)
                            const Text('未发现重复标签、未闭合权重或画师名粘连。',
                                style: TextStyle(fontSize: 13.5, height: 1.5)),
                          for (final i in issues)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 7),
                              child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(Icons.warning_amber_rounded,
                                        size: 16, color: AppColors.rust),
                                    const SizedBox(width: 7),
                                    Expanded(
                                        child: Text(i.message,
                                            style: const TextStyle(
                                                fontSize: 13.5, height: 1.45))),
                                  ]),
                            ),
                          for (final g in glued)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 7),
                              child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(Icons.warning_amber_rounded,
                                        size: 16, color: AppColors.rust),
                                    const SizedBox(width: 7),
                                    Expanded(
                                        child: Text(
                                            '画师名可能粘连：artist:$g 后需空格（只警告，不自动加）',
                                            style: const TextStyle(
                                                fontSize: 13.5, height: 1.45))),
                                  ]),
                            ),
                        ]),
                  ),
                  actions: [
                    if (glued.isNotEmpty)
                      TextButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            applyText(c, fixGluedArtists(c.text));
                            _toast('已为画师名补空格，可撤销');
                          },
                          child: const Text('补空格')),
                    if (duplicatePromptTags(c.text).isNotEmpty)
                      TextButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            showFormatPreview();
                          },
                          child: const Text('格式化去重')),
                    FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: kBlue),
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('知道了')),
                  ],
                ),
              );
            }

            Future<void> showFindReplace() async {
              final findCtrl = TextEditingController();
              final replCtrl = TextEditingController();
              var allFields = false;
              List<(String, HighlightController)> targets() => allFields
                  ? [
                      ('正面', _prompt),
                      ('负面', _uc),
                      for (var i = 0; i < _chars.length; i++) ...[
                        ('${_chars[i].displayName(i)}正面', _chars[i].pos),
                        ('${_chars[i].displayName(i)}负面', _chars[i].neg),
                      ],
                    ]
                  : [(fieldLabel(), controllerFor(tab))];
              await showDialog<void>(
                context: context,
                builder: (ctx) => StatefulBuilder(
                  builder: (ctx, setDlg) {
                    final q = findCtrl.text;
                    final total = q.isEmpty
                        ? 0
                        : targets().fold<int>(
                            0, (a, t) => a + countOccurrences(t.$2.text, q));
                    return AlertDialog(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24)),
                      title: Row(children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                              color: kBlue.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(11)),
                          child: Icon(Icons.find_replace_rounded,
                              size: 19, color: kBlue),
                        ),
                        const SizedBox(width: 10),
                        const Text('查找替换',
                            style: TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w700)),
                      ]),
                      content:
                          Column(mainAxisSize: MainAxisSize.min, children: [
                        TextField(
                          controller: findCtrl,
                          autofocus: true,
                          decoration: InputDecoration(
                              labelText: '查找',
                              hintText: '如 blue hair',
                              filled: true,
                              fillColor: AppColors.fill,
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide.none)),
                          onChanged: (_) => setDlg(() {}),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: replCtrl,
                          decoration: InputDecoration(
                              labelText: '替换为',
                              hintText: '留空即删除',
                              filled: true,
                              fillColor: AppColors.fill,
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide.none)),
                        ),
                        SwitchListTile(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                          tileColor: AppColors.fill,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 12),
                          title: const Text('跨全部字段（正面/负面/角色）',
                              style: TextStyle(fontSize: 13.5)),
                          value: allFields,
                          onChanged: (v) => setDlg(() => allFields = v),
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                                color: total > 0
                                    ? kBlue.withValues(alpha: 0.10)
                                    : AppColors.fill,
                                borderRadius:
                                    BorderRadius.circular(AppRadius.pill)),
                            child: Text(
                                q.isEmpty
                                    ? '输入查找词后显示命中数'
                                    : total == 0
                                        ? '未找到「$q」'
                                        : '共命中 $total 处${allFields ? '（全部字段）' : '（${fieldLabel()}）'}',
                                style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: total > 0 ? kBlue : kGray)),
                          ),
                        ),
                      ]),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('关闭')),
                        TextButton(
                            onPressed: total == 0
                                ? null
                                : () {
                                    final c = controllerFor(tab);
                                    final from = c.selection.isValid
                                        ? c.selection.end
                                        : 0;
                                    final at = nextOccurrence(c.text, q, from);
                                    Navigator.pop(ctx);
                                    if (at >= 0) {
                                      c.selection = TextSelection(
                                          baseOffset: at,
                                          extentOffset: at + q.length);
                                      setSheet(() {});
                                    } else {
                                      _toast('当前字段无命中（命中在其他字段）');
                                    }
                                  },
                            child: const Text('查找下一个')),
                        FilledButton(
                            style:
                                FilledButton.styleFrom(backgroundColor: kBlue),
                            onPressed: total == 0
                                ? null
                                : () {
                                    _pushPromptSnapshot('替换前');
                                    var done = 0;
                                    for (final t in targets()) {
                                      final r = replaceAllInsensitive(
                                          t.$2.text, q, replCtrl.text);
                                      if (r.$2 > 0) {
                                        done += r.$2;
                                        stackFor(t.$2).record(t.$2.text,
                                            nowMs: DateTime.now()
                                                .millisecondsSinceEpoch,
                                            force: true);
                                        t.$2.value = TextEditingValue(
                                          text: r.$1,
                                          selection: TextSelection.collapsed(
                                              offset: r.$1.length),
                                        );
                                      }
                                    }
                                    _syncFixedHighlight();
                                    _saveIndex();
                                    Navigator.pop(ctx);
                                    setSheet(() {});
                                    _toast('已替换 $done 处，可撤销/回滚');
                                  },
                            child: const Text('全部替换')),
                      ],
                    );
                  },
                ),
              );
              findCtrl.dispose();
              replCtrl.dispose();
            }

            String snapTime(int ms) {
              final d = DateTime.fromMillisecondsSinceEpoch(ms);
              String two(int v) => v.toString().padLeft(2, '0');
              return '${d.month}月${d.day}日 ${two(d.hour)}:${two(d.minute)}';
            }

            Future<void> showHistory() async {
              await showDialog<void>(
                context: context,
                builder: (ctx) => StatefulBuilder(
                  builder: (ctx, setDlg) => AlertDialog(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24)),
                    title: const Text('提示词历史',
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w700)),
                    content: SizedBox(
                      width: double.maxFinite,
                      child: _promptHistory.isEmpty
                          ? const Text('暂无快照。编辑后关闭面板会自动存一份，也可点下方「存当前」。',
                              style: TextStyle(fontSize: 13.5, height: 1.5))
                          : ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 420),
                              child: ListView.separated(
                                shrinkWrap: true,
                                itemCount: _promptHistory.length,
                                separatorBuilder: (_, __) =>
                                    const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final snap = _promptHistory[i];
                                  final diff = snapshotTagDiff(
                                      snap, _prompt.text, _uc.text);
                                  final same = snap.fingerprint ==
                                      _currentSnapshot('').fingerprint;
                                  return ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(
                                        '${snap.label} · ${snapTime(snap.createdAt)}${same ? '（与当前相同）' : ''}',
                                        style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600)),
                                    subtitle: Text(
                                      same
                                          ? '正面 ${snap.prompt.length} 字 · 角色 ${snap.characters.length} 个'
                                          : '与当前比：新增 ${diff.$1.length} 标签、移除 ${diff.$2.length} 标签'
                                              '${diff.$1.isEmpty ? '' : '\n新增：${diff.$1.take(6).join(', ')}'}'
                                              '${diff.$2.isEmpty ? '' : '\n移除：${diff.$2.take(6).join(', ')}'}',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: kGray,
                                          height: 1.45),
                                    ),
                                    trailing: same
                                        ? null
                                        : TextButton(
                                            onPressed: () {
                                              _pushPromptSnapshot('回滚前');
                                              _prompt.text = snap.prompt;
                                              _uc.text = snap.uc;
                                              _setCharacters(snap.characters
                                                  .map((c) => c.copy())
                                                  .toList());
                                              charIx = 0;
                                              _syncFixedHighlight();
                                              _relocateSlot();
                                              _syncSlotHighlight();
                                              undoStacks.clear();
                                              completionArmed = false;
                                              _saveIndex();
                                              Navigator.pop(ctx);
                                              setSheet(() {});
                                              _toast('已回滚到该快照（回滚前已另存）');
                                            },
                                            child: const Text('回滚'),
                                          ),
                                  );
                                },
                              ),
                            ),
                    ),
                    actions: [
                      TextButton(
                          onPressed: () {
                            _pushPromptSnapshot('手动快照');
                            setDlg(() {});
                            _toast('已存当前为快照');
                          },
                          child: const Text('存当前')),
                      FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: kBlue),
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('关闭')),
                    ],
                  ),
                ),
              );
            }

            // beta.7：⋯ 小圆钮并入页签头行（三页统一位置），不再单独占行；
            // 待查改右上角小角标，不再挤一行空白（Xie：做小、舒服）。
            Widget promptToolsMenu() {
              final issueCount = promptIssues(controller.text).length +
                  findGluedArtists(controller.text).length;
              final stack = stackFor(controller);
              void applyStack(String? v) {
                if (v == null) return;
                controller.value = TextEditingValue(
                  text: v,
                  selection: TextSelection.collapsed(offset: v.length),
                );
                completionArmed = false;
                _syncFixedHighlight();
                _saveIndex();
                setSheet(() {});
              }

              PopupMenuItem<String> item(String v, IconData icon, String label,
                      {bool enabled = true, String sub = ''}) =>
                  PopupMenuItem(
                    value: v,
                    enabled: enabled,
                    height: 44,
                    child: Row(children: [
                      Icon(icon,
                          size: 18, color: enabled ? kBlue : AppColors.ink3),
                      const SizedBox(width: 10),
                      Text(label,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: enabled ? null : AppColors.ink3)),
                      if (sub.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(sub,
                            style: TextStyle(fontSize: 11.5, color: kGray)),
                      ],
                    ]),
                  );
              return Stack(clipBehavior: Clip.none, children: [
                PopupMenuButton<String>(
                  tooltip: '提示词工具',
                  padding: EdgeInsets.zero,
                  offset: const Offset(0, 40),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.fill,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.more_horiz, size: 19, color: kBlue),
                  ),
                  onSelected: (v) {
                    if (v == 'find') {
                      showFindReplace();
                    } else if (v == 'undo') {
                      applyStack(stack.undo(controller.text));
                    } else if (v == 'redo') {
                      applyStack(stack.redo(controller.text));
                    } else if (v == 'history') {
                      showHistory();
                    } else if (v == 'format') {
                      showFormatPreview();
                    } else if (v == 'check') {
                      showIssues();
                    } else if (v == 'top') {
                      jumpEditor(true);
                    } else if (v == 'bottom') {
                      jumpEditor(false);
                    }
                  },
                  itemBuilder: (_) => [
                    item('find', Icons.search, '查找替换'),
                    item('undo', Icons.undo, '撤销', enabled: stack.canUndo),
                    item('redo', Icons.redo, '重做', enabled: stack.canRedo),
                    item('history', Icons.history, '提示词历史'),
                    item('format', Icons.auto_fix_high_rounded, '一键格式化',
                        sub: '预览后应用'),
                    item('check', Icons.fact_check_outlined, '标签检查',
                        sub: issueCount > 0
                            ? '$issueCount处待查'
                            : '重复 / 未闭合 / 粘连'),
                    item('top', Icons.vertical_align_top_rounded, '回到顶部'),
                    item('bottom', Icons.vertical_align_bottom_rounded, '回到底部'),
                  ],
                ),
                if (issueCount > 0)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: IgnorePointer(
                      child: Container(
                        constraints:
                            const BoxConstraints(minWidth: 15, minHeight: 15),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: AppColors.rust,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                          border: Border.all(
                              color: AppColors.cardSolid, width: 1.5),
                        ),
                        child: Text('$issueCount',
                            style: const TextStyle(
                                fontSize: 9.5,
                                height: 1,
                                fontWeight: FontWeight.w700,
                                color: Colors.white)),
                      ),
                    ),
                  ),
              ]);
            }

            final img = _currentImage;
            return Padding(
              padding: EdgeInsets.only(bottom: keyboard),
              child: Container(
                height: sheetHeight,
                decoration: BoxDecoration(
                  // 审计 P0：提示词面板实底，身后胶囊/看板娘/操作台不透出
                  color: AppColors.cardSolid,
                  borderRadius: BorderRadius.vertical(
                      top: Radius.circular(AppRadius.sheet)),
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
                            borderRadius: BorderRadius.circular(AppRadius.pill),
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
                            if (tab < 3) ...[
                              const SizedBox(width: 6),
                              promptToolsMenu(),
                            ],
                            IconButton(
                              tooltip: '提示词预设',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                  minWidth: 36, minHeight: 36),
                              padding: EdgeInsets.zero,
                              onPressed: _openPresets,
                              icon: Icon(Icons.bookmark_outline,
                                  size: 21, color: kBlue),
                            ),
                            if (_settings.promptFloatPreview &&
                                floatHidden &&
                                img != null)
                              IconButton(
                                tooltip: '显示悬浮预览',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                    minWidth: 36, minHeight: 36),
                                padding: EdgeInsets.zero,
                                onPressed: () =>
                                    setSheet(() => floatHidden = false),
                                icon: Icon(Icons.image_outlined,
                                    size: 21, color: kBlue),
                              ),
                            IconButton(
                              tooltip: '关闭',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                  minWidth: 36, minHeight: 36),
                              padding: EdgeInsets.zero,
                              onPressed: () => Navigator.pop(context),
                              icon: Icon(Icons.close, size: 21, color: kGray),
                            ),
                          ]),
                        ),
                        Expanded(
                          child: tab == 3
                              ? _paramsTab(setSheet,
                                  moreExpanded: paramsMoreExpanded,
                                  onMore: (v) =>
                                      setSheet(() => paramsMoreExpanded = v))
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
                                            color: AppColors.pink,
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
                                            color: AppColors.purple,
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
                                                              fontSize: 12,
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
                                                            BoxDecoration(
                                                          color: AppColors
                                                              .purple
                                                              .withValues(
                                                                  alpha: 0.12),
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
                                                    color: AppColors.pinkSoft
                                                        .withValues(
                                                            alpha: 0.12),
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
                                      if (tab == 2) ...[
                                        // 角色栏（beta.3 打磨）：一张统一卡片两行——
                                        // 行1 角色选择+启用，行2 分段切换+操作组；
                                        // 去掉 ChoiceChip 的重复勾选标记。
                                        Builder(builder: (context) {
                                          if (_chars.isEmpty) {
                                            return Container(
                                              margin: const EdgeInsets.only(
                                                  bottom: 8),
                                              padding: const EdgeInsets.all(14),
                                              decoration: BoxDecoration(
                                                color: AppColors.fill,
                                                borderRadius:
                                                    BorderRadius.circular(
                                                        AppRadius.lg),
                                              ),
                                              child: Row(children: [
                                                Expanded(
                                                  child: Text('暂无角色',
                                                      style: TextStyle(
                                                          fontSize: 13,
                                                          color: kGray)),
                                                ),
                                                FilledButton.icon(
                                                  onPressed: () => setSheet(() {
                                                    _chars.add(_CharEditor(
                                                        CharSlotData()));
                                                    charIx = 0;
                                                    charSub = 0;
                                                    _saveIndex();
                                                  }),
                                                  icon: const Icon(Icons.add,
                                                      size: 16),
                                                  label: const Text('添加角色'),
                                                ),
                                              ]),
                                            );
                                          }
                                          final ix = charIx.clamp(
                                              0, _chars.length - 1);
                                          final e = _chars[ix];
                                          Widget act(IconData icon, String tip,
                                                  VoidCallback? onTap,
                                                  {Color? color}) =>
                                              IconButton(
                                                tooltip: tip,
                                                visualDensity:
                                                    VisualDensity.compact,
                                                constraints:
                                                    const BoxConstraints(
                                                        minWidth: 30,
                                                        minHeight: 32),
                                                padding: EdgeInsets.zero,
                                                onPressed: onTap,
                                                icon: Icon(icon,
                                                    size: 18,
                                                    color: onTap == null
                                                        ? AppColors.ink3
                                                            .withValues(
                                                                alpha: 0.45)
                                                        : (color ??
                                                            AppColors.ink2)),
                                              );
                                          return Container(
                                            margin: const EdgeInsets.only(
                                                bottom: 8),
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: AppColors.fill,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                      AppRadius.lg),
                                            ),
                                            child: Column(children: [
                                              Row(children: [
                                                Expanded(
                                                  child: SizedBox(
                                                    height: 36,
                                                    child: ListView(
                                                      scrollDirection:
                                                          Axis.horizontal,
                                                      children: [
                                                        for (var i = 0;
                                                            i < _chars.length;
                                                            i++)
                                                          Padding(
                                                            padding:
                                                                const EdgeInsets
                                                                    .only(
                                                                    right: 6),
                                                            child:
                                                                GestureDetector(
                                                              onTap: () =>
                                                                  setSheet(() {
                                                                charIx = i;
                                                                completionArmed =
                                                                    false;
                                                              }),
                                                              child: Container(
                                                                padding: const EdgeInsets
                                                                    .symmetric(
                                                                    horizontal:
                                                                        12),
                                                                alignment:
                                                                    Alignment
                                                                        .center,
                                                                decoration:
                                                                    BoxDecoration(
                                                                  color: charIx ==
                                                                          i
                                                                      ? AppColors
                                                                          .blueTint
                                                                      : AppColors
                                                                          .cardSolid,
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                          AppRadius
                                                                              .pill),
                                                                  border: Border
                                                                      .all(
                                                                    color: charIx ==
                                                                            i
                                                                        ? kBlue
                                                                        : AppColors
                                                                            .separator,
                                                                    width:
                                                                        charIx ==
                                                                                i
                                                                            ? 1.4
                                                                            : 1,
                                                                  ),
                                                                ),
                                                                child: Row(
                                                                    mainAxisSize:
                                                                        MainAxisSize
                                                                            .min,
                                                                    children: [
                                                                      Container(
                                                                        width:
                                                                            7,
                                                                        height:
                                                                            7,
                                                                        decoration:
                                                                            BoxDecoration(
                                                                          color: _chars[i].enabled
                                                                              ? kBlue
                                                                              : AppColors.ink3,
                                                                          shape:
                                                                              BoxShape.circle,
                                                                        ),
                                                                      ),
                                                                      const SizedBox(
                                                                          width:
                                                                              6),
                                                                      Text(
                                                                        _chars[i]
                                                                            .displayName(i),
                                                                        style:
                                                                            TextStyle(
                                                                          fontSize:
                                                                              13.5,
                                                                          fontWeight: charIx == i
                                                                              ? FontWeight.w700
                                                                              : FontWeight.w500,
                                                                          color: charIx == i
                                                                              ? kBlueDark
                                                                              : AppColors.ink2,
                                                                        ),
                                                                      ),
                                                                      if (!_chars[
                                                                              i]
                                                                          .enabled)
                                                                        Text(
                                                                          ' · 停用',
                                                                          style:
                                                                              TextStyle(
                                                                            fontSize:
                                                                                11,
                                                                            color:
                                                                                AppColors.ink3,
                                                                          ),
                                                                        ),
                                                                    ]),
                                                              ),
                                                            ),
                                                          ),
                                                        GestureDetector(
                                                          onTap: _chars
                                                                      .length >=
                                                                  6
                                                              ? null
                                                              : () =>
                                                                  setSheet(() {
                                                                    _chars.add(_CharEditor(CharSlotData(
                                                                        x: _chars.length % 2 ==
                                                                                0
                                                                            ? 0.25
                                                                            : 0.75)));
                                                                    charIx =
                                                                        _chars.length -
                                                                            1;
                                                                    charSub = 0;
                                                                    completionArmed =
                                                                        false;
                                                                    _saveIndex();
                                                                  }),
                                                          child: Opacity(
                                                            opacity:
                                                                _chars.length >=
                                                                        6
                                                                    ? 0.4
                                                                    : 1,
                                                            child: Container(
                                                              padding:
                                                                  const EdgeInsets
                                                                      .symmetric(
                                                                      horizontal:
                                                                          11),
                                                              alignment:
                                                                  Alignment
                                                                      .center,
                                                              decoration:
                                                                  BoxDecoration(
                                                                color: AppColors
                                                                    .cardSolid,
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                        AppRadius
                                                                            .pill),
                                                                border: Border.all(
                                                                    color: AppColors
                                                                        .separator),
                                                              ),
                                                              child: Row(
                                                                  mainAxisSize:
                                                                      MainAxisSize
                                                                          .min,
                                                                  children: [
                                                                    Icon(
                                                                        Icons
                                                                            .add,
                                                                        size:
                                                                            15,
                                                                        color:
                                                                            kBlue),
                                                                    const SizedBox(
                                                                        width:
                                                                            3),
                                                                    Text(
                                                                      '添加角色',
                                                                      style:
                                                                          TextStyle(
                                                                        fontSize:
                                                                            13,
                                                                        fontWeight:
                                                                            FontWeight.w500,
                                                                        color: AppColors
                                                                            .ink2,
                                                                      ),
                                                                    ),
                                                                  ]),
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Text('启用',
                                                    style: TextStyle(
                                                        fontSize: 12.5,
                                                        color: AppColors.ink2)),
                                                const SizedBox(width: 5),
                                                IosSwitch(
                                                  compact: true,
                                                  value: e.enabled,
                                                  onChanged: (v) =>
                                                      setSheet(() {
                                                    e.enabled = v;
                                                    _saveIndex();
                                                  }),
                                                ),
                                              ]),
                                              const SizedBox(height: 6),
                                              Row(children: [
                                                Expanded(
                                                  child: Container(
                                                    height: 36,
                                                    padding:
                                                        const EdgeInsets.all(3),
                                                    decoration: BoxDecoration(
                                                      color: AppColors.fill2,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              10),
                                                    ),
                                                    child: Row(children: [
                                                      for (final (v, label)
                                                          in const [
                                                        (0, '正面'),
                                                        (1, '负面'),
                                                        (2, '位置')
                                                      ])
                                                        Expanded(
                                                          child:
                                                              GestureDetector(
                                                            onTap: () =>
                                                                setSheet(() {
                                                              charSub = v;
                                                              completionArmed =
                                                                  false;
                                                            }),
                                                            child: Container(
                                                              alignment:
                                                                  Alignment
                                                                      .center,
                                                              decoration:
                                                                  BoxDecoration(
                                                                color: charSub ==
                                                                        v
                                                                    ? AppColors
                                                                        .cardSolid
                                                                    : Colors
                                                                        .transparent,
                                                                borderRadius:
                                                                    BorderRadius
                                                                        .circular(
                                                                            8),
                                                                boxShadow:
                                                                    charSub == v
                                                                        ? [
                                                                            BoxShadow(
                                                                              color: Colors.black.withValues(alpha: 0.08),
                                                                              blurRadius: 4,
                                                                              offset: const Offset(0, 1),
                                                                            ),
                                                                          ]
                                                                        : null,
                                                              ),
                                                              child: Text(
                                                                label,
                                                                style:
                                                                    TextStyle(
                                                                  fontSize:
                                                                      13.5,
                                                                  fontWeight: charSub ==
                                                                          v
                                                                      ? FontWeight
                                                                          .w700
                                                                      : FontWeight
                                                                          .w500,
                                                                  color: charSub ==
                                                                          v
                                                                      ? AppColors
                                                                          .ink
                                                                      : AppColors
                                                                          .ink2,
                                                                ),
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                    ]),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Container(
                                                  height: 36,
                                                  padding: const EdgeInsets
                                                      .symmetric(horizontal: 4),
                                                  decoration: BoxDecoration(
                                                    color: AppColors.cardSolid,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            AppRadius.pill),
                                                  ),
                                                  child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        act(Icons.edit_outlined,
                                                            '改名', () async {
                                                          final ctrl =
                                                              TextEditingController(
                                                                  text: e.name);
                                                          final name =
                                                              await showDialog<
                                                                  String>(
                                                            context: context,
                                                            builder: (ctx) =>
                                                                AlertDialog(
                                                              shape: RoundedRectangleBorder(
                                                                  borderRadius:
                                                                      BorderRadius
                                                                          .circular(
                                                                              20)),
                                                              title: const Text(
                                                                  '角色改名'),
                                                              content:
                                                                  TextField(
                                                                controller:
                                                                    ctrl,
                                                                autofocus: true,
                                                                maxLength: 12,
                                                                decoration:
                                                                    const InputDecoration(
                                                                        hintText:
                                                                            '如 凌霜（留空显示角色N）'),
                                                              ),
                                                              actions: [
                                                                TextButton(
                                                                    onPressed: () =>
                                                                        Navigator.pop(
                                                                            ctx),
                                                                    child: const Text(
                                                                        '取消')),
                                                                FilledButton(
                                                                    style: FilledButton.styleFrom(
                                                                        backgroundColor:
                                                                            kBlue),
                                                                    onPressed: () =>
                                                                        Navigator.pop(
                                                                            ctx,
                                                                            ctrl.text
                                                                                .trim()),
                                                                    child: const Text(
                                                                        '保存')),
                                                              ],
                                                            ),
                                                          );
                                                          ctrl.dispose();
                                                          if (name != null) {
                                                            setSheet(() =>
                                                                e.name = name);
                                                            _saveIndex();
                                                          }
                                                        }),
                                                        act(
                                                            Icons
                                                                .content_copy_outlined,
                                                            '复制角色',
                                                            _chars.length >= 6
                                                                ? null
                                                                : () {
                                                                    HapticFeedback
                                                                        .selectionClick();
                                                                    AppLog
                                                                        .instance
                                                                        .breadcrumb(
                                                                            '复制角色');
                                                                    setSheet(
                                                                        () {
                                                                      final data =
                                                                          e.toData();
                                                                      if (data
                                                                          .name
                                                                          .trim()
                                                                          .isNotEmpty) {
                                                                        data.name =
                                                                            '${data.name.trim()}副本';
                                                                      }
                                                                      _chars.insert(
                                                                          ix +
                                                                              1,
                                                                          _CharEditor(
                                                                              data));
                                                                      charIx =
                                                                          ix +
                                                                              1;
                                                                      completionArmed =
                                                                          false;
                                                                      _saveIndex();
                                                                      _toast(
                                                                          '已复制为${_chars[charIx].displayName(charIx)}');
                                                                    });
                                                                  }),
                                                        act(
                                                            Icons.chevron_left,
                                                            '左移（顺序即站位）',
                                                            ix <= 0
                                                                ? null
                                                                : () =>
                                                                    setSheet(
                                                                        () {
                                                                      final t =
                                                                          _chars[ix -
                                                                              1];
                                                                      _chars[ix -
                                                                          1] = e;
                                                                      _chars[ix] =
                                                                          t;
                                                                      charIx =
                                                                          ix -
                                                                              1;
                                                                      _saveIndex();
                                                                    })),
                                                        act(
                                                            Icons.chevron_right,
                                                            '右移（顺序即站位）',
                                                            ix >=
                                                                    _chars.length -
                                                                        1
                                                                ? null
                                                                : () =>
                                                                    setSheet(
                                                                        () {
                                                                      final t =
                                                                          _chars[ix +
                                                                              1];
                                                                      _chars[ix +
                                                                          1] = e;
                                                                      _chars[ix] =
                                                                          t;
                                                                      charIx =
                                                                          ix +
                                                                              1;
                                                                      _saveIndex();
                                                                    })),
                                                        act(
                                                            Icons
                                                                .delete_outline,
                                                            '删除此角色', () {
                                                          _pushPromptSnapshot(
                                                              '删除角色前');
                                                          final removed = _chars
                                                              .removeAt(ix);
                                                          var restored = false;
                                                          setSheet(() {
                                                            charIx = _chars
                                                                    .isEmpty
                                                                ? 0
                                                                : ix.clamp(
                                                                    0,
                                                                    _chars.length -
                                                                        1);
                                                            completionArmed =
                                                                false;
                                                          });
                                                          _saveIndex();
                                                          _toastUndo(
                                                              '已删除${removed.displayName(ix)}',
                                                              () {
                                                            restored = true;
                                                            setSheet(() {
                                                              _chars.insert(
                                                                  ix.clamp(
                                                                      0,
                                                                      _chars
                                                                          .length),
                                                                  removed);
                                                              charIx = ix;
                                                            });
                                                            _saveIndex();
                                                          });
                                                          Timer(
                                                              const Duration(
                                                                  seconds: 6),
                                                              () {
                                                            if (!restored) {
                                                              removed.dispose();
                                                            }
                                                          });
                                                        },
                                                            color:
                                                                AppColors.rust),
                                                      ]),
                                                ),
                                              ]),
                                              if (_chars.length > 1) ...[
                                                const SizedBox(height: 6),
                                                Row(children: [
                                                  Icon(Icons.swap_horiz,
                                                      size: 13, color: kGray),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                      '顺序即站位 · 第 ${ix + 1}/${_chars.length} 位',
                                                      style: TextStyle(
                                                          fontSize: 11.5,
                                                          color: kGray)),
                                                  const Spacer(),
                                                  GestureDetector(
                                                    onTap: () => setSheet(() {
                                                      charSub = 2;
                                                      completionArmed = false;
                                                    }),
                                                    child: Text(
                                                        _settings
                                                                .charAutoPosition
                                                            ? '位置 AI 决定 ›'
                                                            : '位置 ${kGridLabels[nearestGridIndex(e.x, e.y)]} ›',
                                                        style: TextStyle(
                                                            fontSize: 11.5,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            color: kBlueDark)),
                                                  ),
                                                ]),
                                              ],
                                            ]),
                                          );
                                        }),
                                      ],
                                      // 补全在编辑区顶部流式占位（不悬浮覆盖）：
                                      // 编辑区被压到补全下方，光标行始终可见，
                                      // 参考图浮层在输入框上方留可见行的效果。
                                      if (showCompletionLayer)
                                        Container(
                                          margin:
                                              const EdgeInsets.only(bottom: 8),
                                          padding: const EdgeInsets.fromLTRB(
                                              6, 2, 6, 5),
                                          decoration: BoxDecoration(
                                            // 实底卡片流式占位，不覆盖原文
                                            color: AppColors.cardSolid,
                                            borderRadius: BorderRadius.circular(
                                                AppRadius.lg),
                                            border: Border.all(
                                                color: AppColors.separator),
                                            boxShadow: const [
                                              BoxShadow(
                                                  color: Color(0x0F000000),
                                                  blurRadius: 12,
                                                  offset: Offset(0, 3)),
                                            ],
                                          ),
                                          child: Stack(children: [
                                            Column(children: [
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    right: 26),
                                                // 分类横滑右缘渐隐，提示还有分类可滑（审计 P1 截断）
                                                child: Stack(children: [
                                                  _categoryRow(category, counts,
                                                      (c) {
                                                    setSheet(
                                                        () => category = c);
                                                  }),
                                                  Positioned(
                                                    right: 0,
                                                    top: 0,
                                                    bottom: 0,
                                                    width: 26,
                                                    child: IgnorePointer(
                                                      child: DecoratedBox(
                                                        decoration:
                                                            BoxDecoration(
                                                          gradient:
                                                              LinearGradient(
                                                            colors: [
                                                              AppColors
                                                                  .cardSolid
                                                                  .withValues(
                                                                      alpha: 0),
                                                              AppColors
                                                                  .cardSolid,
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ]),
                                              ),
                                              const SizedBox(height: 4),
                                              SizedBox(
                                                height: suggestions.isEmpty
                                                    ? 104
                                                    : completionListHeight,
                                                child: suggestions.isEmpty
                                                    ? _completionEmptyGuide(
                                                        segment,
                                                        (tag) => insertTag(
                                                            TagItem(tag, '', '',
                                                                0, 0)))
                                                    : NotificationListener<
                                                        ScrollNotification>(
                                                        onNotification: (n) {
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
                                                        child: GridView.builder(
                                                          physics:
                                                              const ClampingScrollPhysics(),
                                                          padding:
                                                              const EdgeInsets
                                                                  .fromLTRB(
                                                                  2, 2, 2, 4),
                                                          gridDelegate:
                                                              const SliverGridDelegateWithFixedCrossAxisCount(
                                                            crossAxisCount: 2,
                                                            mainAxisExtent: 58,
                                                            crossAxisSpacing: 6,
                                                            mainAxisSpacing: 6,
                                                          ),
                                                          itemCount:
                                                              visibleSuggestions
                                                                  .length,
                                                          itemBuilder:
                                                              (context, i) {
                                                            final t =
                                                                visibleSuggestions[
                                                                    i];
                                                            final isWritten =
                                                                writtenSet
                                                                    .contains(t
                                                                        .en
                                                                        .toLowerCase());
                                                            final isPicked =
                                                                multiSelect
                                                                    .contains(
                                                                        t.en);
                                                            return InkWell(
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          12),
                                                              onTap: () {
                                                                if (multiSelect
                                                                    .isNotEmpty) {
                                                                  setSheet(() {
                                                                    isPicked
                                                                        ? multiSelect.remove(t
                                                                            .en)
                                                                        : multiSelect
                                                                            .add(t.en);
                                                                  });
                                                                } else {
                                                                  insertTag(t);
                                                                }
                                                              },
                                                              onLongPress: () {
                                                                if (multiSelect
                                                                    .isEmpty) {
                                                                  _showTagInfo(
                                                                      context,
                                                                      t,
                                                                      onMulti: () =>
                                                                          setSheet(() =>
                                                                              multiSelect.add(t.en)));
                                                                } else {
                                                                  setSheet(() {
                                                                    isPicked
                                                                        ? multiSelect.remove(t
                                                                            .en)
                                                                        : multiSelect
                                                                            .add(t.en);
                                                                  });
                                                                }
                                                              },
                                                              child: Opacity(
                                                                opacity:
                                                                    isWritten &&
                                                                            !isPicked
                                                                        ? 0.52
                                                                        : 1,
                                                                child:
                                                                    Container(
                                                                  padding:
                                                                      const EdgeInsets
                                                                          .fromLTRB(
                                                                          10,
                                                                          7,
                                                                          8,
                                                                          6),
                                                                  decoration:
                                                                      BoxDecoration(
                                                                    color: isPicked
                                                                        ? kBlue.withValues(
                                                                            alpha:
                                                                                0.12)
                                                                        : AppColors
                                                                            .fill,
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            12),
                                                                    border: Border(
                                                                        bottom: BorderSide(
                                                                            color:
                                                                                _catColor(t.category),
                                                                            width: 2)),
                                                                  ),
                                                                  child: Column(
                                                                    crossAxisAlignment:
                                                                        CrossAxisAlignment
                                                                            .start,
                                                                    mainAxisAlignment:
                                                                        MainAxisAlignment
                                                                            .center,
                                                                    children: [
                                                                      Row(
                                                                          children: [
                                                                            Flexible(child: Text(t.en, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: -0.25, color: kBlue))),
                                                                            const SizedBox(width: 6),
                                                                            if (isWritten ||
                                                                                isPicked)
                                                                              Text(isWritten ? '已写' : '已选', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: kGray))
                                                                            else if (_settings.showHeat)
                                                                              Text(t.count >= 1000 ? '${(t.count / 1000).toStringAsFixed(t.count >= 10000 ? 0 : 1)}K' : '${t.count}', style: TextStyle(fontSize: 10.5, color: AppColors.ink3)),
                                                                          ]),
                                                                      const SizedBox(
                                                                          height:
                                                                              3),
                                                                      Text(
                                                                        _settings.showCnName &&
                                                                                t.cn.isNotEmpty
                                                                            ? t.cn
                                                                            : '未汉化',
                                                                        maxLines:
                                                                            1,
                                                                        overflow:
                                                                            TextOverflow.ellipsis,
                                                                        style: TextStyle(
                                                                            fontSize:
                                                                                12,
                                                                            color:
                                                                                kGray),
                                                                      ),
                                                                    ],
                                                                  ),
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
                                                  child: Icon(Icons.close,
                                                      size: 13, color: kGray),
                                                ),
                                              ),
                                            ),
                                          ]),
                                        ),
                                      Expanded(
                                        child: (tab == 2 &&
                                                charSub == 2 &&
                                                _chars.isNotEmpty)
                                            ? _charPositionPanel(
                                                _chars[charIx.clamp(
                                                    0, _chars.length - 1)],
                                                charIx.clamp(
                                                    0, _chars.length - 1),
                                                setSheet)
                                            : Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 13,
                                                        vertical: 11),
                                                decoration: BoxDecoration(
                                                  color: AppColors.fillSolid,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          AppRadius.lg),
                                                ),
                                                // 选中态深蓝底，与权重浅底+下划线分离
                                                child: Theme(
                                                  data: Theme.of(context)
                                                      .copyWith(
                                                    textSelectionTheme:
                                                        TextSelectionThemeData(
                                                      selectionColor: AppColors
                                                          .blue
                                                          .withValues(
                                                              alpha: 0.30),
                                                      cursorColor: kBlue,
                                                      selectionHandleColor:
                                                          kBlue,
                                                    ),
                                                  ),
                                                  child: TextField(
                                                    controller: controller,
                                                    scrollController:
                                                        editorScroll,
                                                    // 补全占位后编辑区变矮：
                                                    // 光标行上下留白，
                                                    // 打字时自动滚入可见区
                                                    scrollPadding:
                                                        const EdgeInsets
                                                            .fromLTRB(
                                                            12, 12, 12, 36),
                                                    maxLines: null,
                                                    expands: true,
                                                    cursorColor: kBlue,
                                                    textAlignVertical:
                                                        TextAlignVertical.top,
                                                    style: TextStyle(
                                                        fontSize: 12.5,
                                                        height: 1.78,
                                                        letterSpacing: -0.125,
                                                        color: kInk),
                                                    decoration: InputDecoration(
                                                      border: InputBorder.none,
                                                      hintText: tab == 0
                                                          ? '正面提示词（支持中文/拼音补全）'
                                                          : tab == 1 ||
                                                                  _chars.isEmpty
                                                              ? '负面提示词'
                                                              : charSub == 1
                                                                  ? '${_chars[charIx.clamp(0, _chars.length - 1)].displayName(charIx)} 负面提示词'
                                                                  : '${_chars[charIx.clamp(0, _chars.length - 1)].displayName(charIx)} 正面（自动加 girl 前缀）',
                                                      hintStyle: TextStyle(
                                                          color: kGray,
                                                          fontSize: 13),
                                                    ),
                                                    onChanged: (v) {
                                                      final prev =
                                                          lastTexts[controller];
                                                      if (prev != null &&
                                                          prev != v) {
                                                        stackFor(controller).record(
                                                            prev,
                                                            nowMs: DateTime
                                                                    .now()
                                                                .millisecondsSinceEpoch);
                                                      }
                                                      setSheet(() {
                                                        completionArmed = true;
                                                        completionDismissed =
                                                            false;
                                                      });
                                                    },
                                                    contextMenuBuilder:
                                                        (ctx, editableState) {
                                                      final sel =
                                                          controller.selection;
                                                      final hasSel = tab == 0 &&
                                                          sel.isValid &&
                                                          !sel.isCollapsed;
                                                      final items =
                                                          <ContextMenuButtonItem>[
                                                        if (hasSel &&
                                                            _fixedMode)
                                                          ContextMenuButtonItem(
                                                            label: '设为固定标签',
                                                            onPressed: () {
                                                              final a = sel
                                                                  .start
                                                                  .clamp(
                                                                      0,
                                                                      controller
                                                                          .text
                                                                          .length);
                                                              final b = sel.end
                                                                  .clamp(
                                                                      0,
                                                                      controller
                                                                          .text
                                                                          .length);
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
                                                                sel.start <
                                                                    e.end &&
                                                                sel.end >
                                                                    e.start))
                                                          ContextMenuButtonItem(
                                                            label: '取消固定',
                                                            onPressed: () {
                                                              _removeFixedOverlapping(
                                                                  sel.start,
                                                                  sel.end);
                                                              editableState
                                                                  .hideToolbar();
                                                              setSheet(() {});
                                                            },
                                                          ),
                                                        if (hasSel &&
                                                            _artistTestMode)
                                                          ContextMenuButtonItem(
                                                            label: '设为画师替换位',
                                                            onPressed: () {
                                                              final a = sel
                                                                  .start
                                                                  .clamp(
                                                                      0,
                                                                      controller
                                                                          .text
                                                                          .length);
                                                              final b = sel.end
                                                                  .clamp(
                                                                      0,
                                                                      controller
                                                                          .text
                                                                          .length);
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
                                      ),
                                      if (findGluedArtists(controller.text)
                                          .isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Container(
                                          padding: const EdgeInsets.fromLTRB(
                                              12, 7, 6, 7),
                                          decoration: BoxDecoration(
                                            color: AppColors.warnBg,
                                            borderRadius: BorderRadius.circular(
                                                AppRadius.md),
                                            border: Border.all(
                                                color: AppColors.rust
                                                    .withValues(alpha: 0.2)),
                                          ),
                                          child: Row(children: [
                                            Icon(Icons.warning_amber_rounded,
                                                size: 16,
                                                color: AppColors.rust),
                                            const SizedBox(width: 7),
                                            Expanded(
                                              child: Text(
                                                '画师名可能粘连：${findGluedArtists(controller.text).map((n) => 'artist:$n').join('、')} 名字后需空格，否则可能出鬼图',
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    height: 1.35,
                                                    color: AppColors.rust),
                                              ),
                                            ),
                                            TextButton(
                                              onPressed: () {
                                                for (final c in [
                                                  _prompt,
                                                  _uc,
                                                  for (final e in _chars) e.pos,
                                                  for (final e in _chars) e.neg,
                                                ]) {
                                                  final fixed =
                                                      fixGluedArtists(c.text);
                                                  if (fixed != c.text) {
                                                    stackFor(c).record(c.text,
                                                        nowMs: DateTime.now()
                                                            .millisecondsSinceEpoch,
                                                        force: true);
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
                                                _toast('已为画师名补空格，可撤销');
                                              },
                                              child: const Text('一键修复'),
                                            ),
                                          ]),
                                        ),
                                      ],
                                    ]),
                                  ]),
                                ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                          child: Row(children: [
                            Expanded(
                              child: Text(
                                _costTextShort,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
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
                        !floatHidden &&
                        !(keyboard > 0 && showCompletionLayer))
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
                              borderRadius: BorderRadius.circular(AppRadius.lg),
                              border: Border.all(
                                  color: AppColors.frostedBorder, width: 1.5),
                              boxShadow: const [
                                BoxShadow(
                                    color: Color(0x33000000),
                                    blurRadius: 20,
                                    offset: Offset(0, 8)),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(AppRadius.lg),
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
                                        color: AppColors.badge,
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
                                                style: TextStyle(
                                                    fontSize: 10.5,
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
                                                    BorderRadius.circular(
                                                        AppRadius.pill),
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
    ).whenComplete(() {
      dictTimer?.cancel();
      dictGen++;
      editorScroll.dispose();
      // 自动快照：本次编辑改动过整组才存，相同内容去重在 _push 内
      if (_currentSnapshot('').fingerprint != openFingerprint) {
        _pushPromptSnapshot('自动快照');
      }
      _saveIndex();
    });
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

  /// 补全行长按：标签详情（中文说明）；无中文译名时 ECDICT 替补释义。
  /// [onMulti] 非空时提供「加入多选」，长按看说明不丢多选入口。
  Future<void> _showTagInfo(BuildContext context, TagItem t,
      {VoidCallback? onMulti}) async {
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
          if (onMulti != null)
            TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  onMulti();
                },
                child: const Text('加入多选')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kBlue),
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭')),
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

  /// 补全空结果引导：说明可试中文/拼音/英文，并给出最近使用词点选插入，
  /// 不再空白一片让用户以为补全坏了。
  Widget _completionEmptyGuide(
      String segment, ValueChanged<String> onPickRecent) {
    final recent = CompletionHistory.instance.recentTags();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('未找到「$segment」匹配标签，试试中文、拼音首字母或英文片段',
              style: TextStyle(color: kGray, fontSize: 13, height: 1.4)),
          if (recent.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('最近使用',
                style: TextStyle(
                    color: kGray, fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in recent)
                  InkWell(
                    onTap: () => onPickRecent(t),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: AppColors.fill,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                      child: Text(t,
                          style: TextStyle(color: kInk, fontSize: 12.5)),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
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
      child:
          Text(text, style: TextStyle(fontSize: 12, color: kGray, height: 1.5)),
    );
  }

  Widget _paramsTab(StateSetter setSheet,
      {required bool moreExpanded, required ValueChanged<bool> onMore}) {
    void update(VoidCallback fn) {
      setState(fn);
      setSheet(() {});
      _persistParams(); // 参数页任何改动都记忆，重启保留
    }

    final labelStyle =
        TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kGray);
    final valueStyle = TextStyle(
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
            borderRadius: BorderRadius.circular(AppRadius.chip),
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
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(label, style: labelStyle),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: kBlue.withOpacity(0.10),
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Text(value, style: valueStyle),
          ),
        ]),
        SizedBox(height: 30, child: slider),
      ]);
    }

    final samplerLabel = _sampler == 'k_euler_ancestral'
        ? 'Euler Ancestral'
        : _sampler == 'k_dpmpp_2m'
            ? 'DPM++ 2M'
            : 'Euler';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
      children: [
        // 审计 P1：费用随参数实时一行 + 种子上移置顶，不再沉底
        Container(
          padding: const EdgeInsets.fromLTRB(14, 9, 8, 9),
          decoration: BoxDecoration(
            color: AppColors.fillSolid,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: Column(children: [
            Row(children: [
              Icon(Icons.payments_outlined, size: 16, color: kBlue),
              const SizedBox(width: 7),
              Expanded(
                child: Text('费用 $_costTextShort · $_width×$_height · $_steps 步',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _inQuota ? kBlue : kInk)),
              ),
            ]),
            const SizedBox(height: 7),
            Row(children: [
              Text('种子', style: labelStyle),
              const SizedBox(width: 10),
              Expanded(
                child: Text('$_seed',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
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
          ]),
        ),
        const SizedBox(height: 16),
        Text('尺寸', style: labelStyle),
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
        const SizedBox(height: 10),
        // 审计 P1：采样器/官方预设折叠分组（内容与拼接逻辑不变，预设不动）
        GestureDetector(
          onTap: () => onMore(!moreExpanded),
          behavior: HitTestBehavior.opaque,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.fillSolid,
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            child: Row(children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('采样器与官方预设',
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(
                          '$samplerLabel · 正面${qualityLabel(effectiveQuality(_model.id, _quality))} · 负面${ucPresetLabel(effectiveUcPreset(_model.id, _ucPreset))}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: kGray)),
                    ]),
              ),
              Icon(moreExpanded ? Icons.expand_less : Icons.expand_more,
                  color: kGray),
            ]),
          ),
        ),
        if (moreExpanded) ...[
          const SizedBox(height: 14),
          Text('采样器', style: labelStyle),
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
          Text('官方质量预设 · 正面', style: labelStyle),
          const SizedBox(height: 7),
          chipRow([
            for (final q in qualityOptionsFor(_model.id))
              chip(qualityLabel(q), effectiveQuality(_model.id, _quality) == q,
                  () => update(() => _quality = q)),
          ]),
          if (!_model.isV5)
            Padding(
              padding: EdgeInsets.only(top: 5),
              child: Text('V4.5 官方无 Light 档，只有 Standard',
                  style: TextStyle(fontSize: 12, color: kGray)),
            ),
          _presetPreview(effectiveQuality(_model.id, _quality) == 'off'
              ? '不添加官方正面质量词'
              : '生成时拼到正面末尾：${officialQualitySuffix(_model.id, _quality)}'),
          const SizedBox(height: 14),
          Text('官方质量预设 · 负面 UC', style: labelStyle),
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
            Padding(
              padding: EdgeInsets.only(top: 5),
              child: Text('V4.5 Curated 官方无兽人聚焦档',
                  style: TextStyle(fontSize: 12, color: kGray)),
            ),
          _presetPreview(effectiveUcPreset(_model.id, _ucPreset) == 'none'
              ? '不添加官方负面预设，只用你的负面文本'
              : '生成时拼到负面最前：${officialUcPrefix(_model.id, _ucPreset)}'),
          Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('预设只在生成时拼接，不改写你的提示词、负面与固定标签；选择会被记忆。',
                style: TextStyle(fontSize: 12, color: kGray, height: 1.45)),
          ),
        ],
        const SizedBox(height: 16),
      ],
    );
  }
}
