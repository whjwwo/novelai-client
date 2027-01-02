import 'dart:async';
import 'dart:io';

import 'app_log.dart';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_settings.dart';
import 'background_gen.dart';
import 'compare.dart';
import 'metadata_guard.dart';
import 'save_export.dart';
import 'theme.dart';
import 'upscale_logic.dart';

Color get _blue => AppColors.blue;
Color get _blueDark => AppColors.blueDeep;
Color get _ink => AppColors.ink;
Color get _gray => AppColors.ink2;
Color get _card => AppColors.fillSolid;

class UpscaleModel {
  final String dirName; // 模型目录名（内置在 assets/realsr，可选下载在文档目录）
  final String label;
  final List<int> scales;
  final String desc;

  /// 相对耗时系数（v3-anime=1）：x4plus 是 23 块 RRDB，慢一个量级。
  final double speedFactor;

  /// 可选下载模型（不进 APK，首次使用下载）：param/bin 直链与确切字节数。
  final String? downloadParamUrl;
  final String? downloadBinUrl;
  final int downloadParamBytes;
  final int downloadBinBytes;

  /// SPAN 系 param blob 名 in0/out0，下载后改名为引擎读的 data/output。
  final bool renameBlobs;

  /// 磁盘上的模型目录名（默认同 dirName）。realsr-ncnn 按目录名判定类型：
  /// 路径须含 models-DF2K / models-Real / models-ESRGAN 之一，否则报
  /// unknown model dir type（beta.14/15 三个可选模型全栽在这）。dirName
  /// 是设置里存的 id 不能改，可选模型用带 models-Real 前缀的磁盘目录名。
  final String? engineDirName;

  String get diskDirName => engineDirName ?? dirName;

  const UpscaleModel(this.dirName, this.label, this.scales, this.desc,
      {this.speedFactor = 1,
      this.downloadParamUrl,
      this.downloadBinUrl,
      this.downloadParamBytes = 0,
      this.downloadBinBytes = 0,
      this.renameBlobs = false,
      this.engineDirName});

  bool get downloadable => downloadParamUrl != null && downloadBinUrl != null;
  int get downloadBytes => downloadParamBytes + downloadBinBytes;
  String get downloadSizeLabel =>
      '${(downloadBytes / 1048576).toStringAsFixed(downloadBytes > 10485760 ? 0 : 1)} MB';
}

const List<UpscaleModel> kUpscaleModels = [
  UpscaleModel('models-Real-ESRGANv3-anime', 'v3-anime（推荐）', [2, 3, 4],
      '动漫图通用，x2/x3/x4，速度与画质均衡 · 内置'),
  UpscaleModel('models-illustrationjanai-span', 'IllustrationJaNai（插画）', [2],
      '专为彩色插画训练，线条与细节更锐，仅 x2 · 非商用许可',
      speedFactor: 0.7,
      downloadParamUrl:
          'https://github.com/GuptaAman777/mangajanai-illustrationjanai-ncnn-vulkan/releases/download/v1.0.0/2x_IllustrationJaNai_V3detail_SPAN_S_40k_fp16.ncnn.param',
      downloadBinUrl:
          'https://github.com/GuptaAman777/mangajanai-illustrationjanai-ncnn-vulkan/releases/download/v1.0.0/2x_IllustrationJaNai_V3detail_SPAN_S_40k_fp16.ncnn.bin',
      downloadParamBytes: 5834,
      downloadBinBytes: 823528,
      renameBlobs: true,
      engineDirName: 'models-Real-illustrationjanai-span'),
  UpscaleModel('models-nomosuni-span', 'NomosUni（半写实快）', [2],
      '半写实/厚涂保纹理与景深，不扁平化，仅 x2 · CC BY',
      speedFactor: 0.8,
      downloadParamUrl:
          'https://raw.githubusercontent.com/Viel0320/komikku_img_upscale/8e76c6526c1404fae446d20917d757cc0c7e421e/app/src/main/assets/span-nomosuni/2x-NomosUni-SPAN-multijpg-ldl/2x-NomosUni-SPAN-multijpg-ldl.param',
      downloadBinUrl:
          'https://raw.githubusercontent.com/Viel0320/komikku_img_upscale/8e76c6526c1404fae446d20917d757cc0c7e421e/app/src/main/assets/span-nomosuni/2x-NomosUni-SPAN-multijpg-ldl/2x-NomosUni-SPAN-multijpg-ldl.bin',
      downloadParamBytes: 6046,
      downloadBinBytes: 1642900,
      renameBlobs: true,
      engineDirName: 'models-Real-nomosuni-span'),
  UpscaleModel('models-realesrgan-x4plus', 'x4plus（半写实强）', [4],
      '补纹理最强，半写实/照片向，仅 x4，慢且吃内存 · BSD-3',
      speedFactor: 6,
      downloadParamUrl:
          'https://huggingface.co/edgetools/realesrgan/resolve/main/realesrgan-x4plus.param',
      downloadBinUrl:
          'https://huggingface.co/edgetools/realesrgan/resolve/main/realesrgan-x4plus.bin',
      downloadParamBytes: 116029,
      downloadBinBytes: 33424520,
      engineDirName: 'models-Real-x4plus'),
  UpscaleModel(
      'models-Real-ESRGAN-anime', 'anime', [4], '旧版动漫模型，仅 x4，线条更锐但更慢 · 内置',
      speedFactor: 3),
  UpscaleModel(
      'models-RealeSR-general-v3', 'general-v3', [4], '通用/写实向，仅 x4，照片类更合适 · 内置',
      speedFactor: 1.2),
];

/// 可选模型下载与存放：文档目录 realsr-models/<dir>/x<scale>.{param,bin}，
/// 原生层以绝对路径 modelDirPath 读取（校验在 filesDir/app_flutter 内）。
class UpscaleModelStore {
  static Future<Directory> dirFor(UpscaleModel model) async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/realsr-models/${model.diskDirName}');
    // beta.14/15 已下载到旧目录名（引擎不认），原地改名迁移免重下。
    if (model.diskDirName != model.dirName && !await dir.exists()) {
      final legacy = Directory('${docs.path}/realsr-models/${model.dirName}');
      if (await legacy.exists()) {
        try {
          await legacy.rename(dir.path);
        } catch (_) {}
      }
    }
    return dir;
  }

  static Future<bool> isDownloaded(UpscaleModel model, int scale) async {
    if (!model.downloadable) return true;
    final dir = await dirFor(model);
    final param = File('${dir.path}/x$scale.param');
    final bin = File('${dir.path}/x$scale.bin');
    return await param.exists() &&
        await bin.exists() &&
        await bin.length() == model.downloadBinBytes &&
        await param.length() > 0;
  }

  /// 可选模型实际占用字节（设置页模型管理列表用）：磁盘目录 +
  /// beta.14/15 旧目录名残留都算，含 .part 半成品。
  static Future<int> diskBytes(UpscaleModel model) async {
    if (!model.downloadable) return 0;
    final docs = await getApplicationDocumentsDirectory();
    var total = 0;
    for (final name in {model.diskDirName, model.dirName}) {
      final dir = Directory('${docs.path}/realsr-models/$name');
      if (!await dir.exists()) continue;
      await for (final e in dir.list(recursive: true)) {
        if (e is File) {
          try {
            total += await e.length();
          } catch (_) {}
        }
      }
    }
    return total;
  }

  /// 删除可选模型文件（设置页模型管理）：磁盘目录与旧目录名残留
  /// 一并删；不改设置里选中的模型，下次超分用到时自动重新下载。
  static Future<void> deleteModel(UpscaleModel model) async {
    if (!model.downloadable) return;
    final docs = await getApplicationDocumentsDirectory();
    for (final name in {model.diskDirName, model.dirName}) {
      final dir = Directory('${docs.path}/realsr-models/$name');
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (e) {
        AppLog.instance.warn('超分', '删除模型 ${model.label} 失败：$e');
        rethrow;
      }
    }
    AppLog.instance.info('超分', '已删除可选模型 ${model.label}');
  }

  /// 下载 param+bin（.part 临时文件，字节数校验后改名落位）。
  /// [onProgress] 0..1；[client] 供外部取消（close force）。
  static Future<String> ensureDownloaded(
    UpscaleModel model,
    int scale, {
    void Function(double pct)? onProgress,
    HttpClient? client,
  }) async {
    final dir = await dirFor(model);
    if (await isDownloaded(model, scale)) return dir.path;
    await dir.create(recursive: true);
    final http = client ?? HttpClient();
    var received = 0;
    Future<void> fetch(String url, File dest, int expectBytes,
        {bool isParam = false}) async {
      final req = await http.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, 'ShuiCangYu/0.9');
      final res = await req.close();
      if (res.statusCode != 200) {
        throw Exception('下载失败 HTTP ${res.statusCode}');
      }
      final part = File('${dest.path}.part');
      final sink = part.openWrite();
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          received += chunk.length;
          if (model.downloadBytes > 0) {
            onProgress?.call((received / model.downloadBytes).clamp(0.0, 1.0));
          }
        }
      } finally {
        await sink.close();
      }
      final len = await part.length();
      if (expectBytes > 0 && len != expectBytes) {
        await part.delete();
        throw Exception('模型文件大小不符（$len ≠ $expectBytes），请重试');
      }
      if (isParam && model.renameBlobs) {
        final text = await part.readAsString();
        await part.writeAsString(renameSpanParamBlobs(text));
      }
      if (await dest.exists()) await dest.delete();
      await part.rename(dest.path);
    }

    try {
      await fetch(model.downloadParamUrl!, File('${dir.path}/x$scale.param'),
          model.downloadParamBytes,
          isParam: true);
      await fetch(model.downloadBinUrl!, File('${dir.path}/x$scale.bin'),
          model.downloadBinBytes);
    } catch (_) {
      // 清理半成品，避免下次误判已下载
      for (final ext in ['param.part', 'bin.part']) {
        try {
          final f = File('${dir.path}/x$scale.$ext');
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      rethrow;
    }
    AppLog.instance.info('超分', '可选模型下载完成 ${model.label}');
    return dir.path;
  }
}

class UpscaleResult {
  final String outputPath;
  final int width;
  final int height;
  final bool stripped;
  final String verifyReport;
  final MetadataCheck? check;
  const UpscaleResult({
    required this.outputPath,
    required this.width,
    required this.height,
    required this.stripped,
    required this.verifyReport,
    this.check,
  });
}

/// RealSR 原生引擎通道封装。协议见 docs/realsr-native.md。
class RealsrEngine {
  static const MethodChannel _method = MethodChannel('novelai_client/realsr');
  static const EventChannel _progress =
      EventChannel('novelai_client/realsr_progress');

  static Future<bool> isSupported() async {
    try {
      return await _method.invokeMethod<bool>('isSupported') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Stream<Map<dynamic, dynamic>> progressStream() =>
      _progress.receiveBroadcastStream().map(
            (e) => (e as Map).cast<dynamic, dynamic>(),
          );

  static Future<UpscaleResult> upscale({
    required String inputPath,
    required String outputPath,
    required String modelDirName,
    String? modelDirPath,
    required int scale,
    required bool stripMetadata,
    required bool deepAntiWatermark,
    bool customMetaEnabled = false,
    String customMetaPositive = '',
    String customMetaNegative = '',
  }) async {
    final head = await _readHead(inputPath);
    if (!isUpscaleInputSupported(head)) {
      throw Exception('不支持的输入格式（仅 PNG/JPEG/WebP，GIF 请先转 PNG）');
    }
    final size = parseImageSizeHeader(head);
    if (size != null) {
      final check = checkUpscaleSize(size.$1, size.$2, scale);
      if (!check.ok) throw Exception(check.reason);
    }
    try {
      return await _upscaleInner(
        inputPath: inputPath,
        outputPath: outputPath,
        modelDirName: modelDirName,
        modelDirPath: modelDirPath,
        scale: scale,
        stripMetadata: stripMetadata,
        deepAntiWatermark: deepAntiWatermark,
        customMetaEnabled: customMetaEnabled,
        customMetaPositive: customMetaPositive,
        customMetaNegative: customMetaNegative,
      );
    } catch (_) {
      try {
        final f = File(outputPath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
      rethrow;
    }
  }

  static Future<List<int>> _readHead(String path) async {
    final raf = await File(path).open();
    try {
      return await raf.read(65536);
    } finally {
      await raf.close();
    }
  }

  static Future<UpscaleResult> _upscaleInner({
    required String inputPath,
    required String outputPath,
    required String modelDirName,
    String? modelDirPath,
    required int scale,
    required bool stripMetadata,
    required bool deepAntiWatermark,
    bool customMetaEnabled = false,
    String customMetaPositive = '',
    String customMetaNegative = '',
  }) async {
    final res = await _method.invokeMapMethod<String, dynamic>('upscale', {
      'inputPath': inputPath,
      'outputPath': outputPath,
      'modelDirName': modelDirName,
      if (modelDirPath != null) 'modelDirPath': modelDirPath,
      'scale': scale,
      'stripMetadata': stripMetadata,
      'deepAntiWatermark': deepAntiWatermark,
    });
    if (res == null) throw Exception('超分引擎无响应');
    var stripped = res['stripped'] == true;
    var report = res['verifyReport'] as String? ?? '';
    MetadataCheck? check;
    if (stripMetadata) {
      check = await MetadataGuard.enforce(
        path: outputPath,
        customEnabled: customMetaEnabled,
        customPositive: customMetaPositive,
        customNegative: customMetaNegative,
      );
      stripped = stripped && check.passed;
      report = '$report\n${check.items.join('\n')}\n检测结论：${check.summary}';
    }
    return UpscaleResult(
      outputPath: res['outputPath'] as String? ?? outputPath,
      width: (res['width'] as num?)?.toInt() ?? 0,
      height: (res['height'] as num?)?.toInt() ?? 0,
      stripped: stripped,
      verifyReport: report,
      check: check,
    );
  }

  static Future<void> cancel() async {
    try {
      await _method.invokeMethod('cancel');
    } catch (_) {}
  }
}

/// 超分面板（审计 P0+P1）：实底、常驻底栏、输入图摘要、模型单选列表、
/// 本次/自动（长期）/高级三段折叠、运行进度卡、错误条、完成态再超一版。
class UpscaleSheet extends StatefulWidget {
  final String inputPath;
  final String outputPath;

  /// 输入已是超分副本时的倍数标记（如 x2），摘要行橙色提示收益低。
  final String? alreadyUpscaledLabel;
  final void Function(
          UpscaleResult result, UpscaleModel model, int scale, bool stripped)
      onDone;
  /// 主页进度胶囊数据源（转发任务状态）。
  static final taskN = _UpscaleSheetState.taskN;

  const UpscaleSheet({
    super.key,
    required this.inputPath,
    required this.outputPath,
    this.alreadyUpscaledLabel,
    required this.onDone,
  });

  @override
  State<UpscaleSheet> createState() => _UpscaleSheetState();
}

class _UpscaleSheetState extends State<UpscaleSheet> {
  UpscaleModel _model = kUpscaleModels.first;
  int _scale = 2;
  bool _strip = true;
  bool _deep = true;
  bool _auto = false;
  bool _autoStrip = false;
  bool _customMeta = false;
  final TextEditingController _customPos = TextEditingController();
  final TextEditingController _customNeg = TextEditingController();
  MetadataCheck? _check;
  bool _running = false;
  bool _downloading = false;
  bool _cancelling = false;
  bool? _supported;
  String _stage = '';
  double _percent = -1;
  int _inW = 0;
  int _inH = 0;
  StreamSubscription<Map<dynamic, dynamic>>? _sub;
  UpscaleResult? _result;
  bool _doneNotified = false;
  late String _outputPath = widget.outputPath;
  bool _autoExpanded = false;
  bool _advancedExpanded = false;
  String? _error;
  String? _errorHint;
  final Map<String, bool> _downloaded = {};
  double _downloadPct = 0;
  HttpClient? _downloadClient;
  Timer? _elapsedTimer;
  int _elapsedSec = 0;
  int _resultElapsedSec = 0;
  int _resultBytes = 0;
  bool _runStrip = true;
  UpscaleModel? _runModel;
  int _runScale = 2;

  bool get _busy => _running || _downloading;

  // ---- 全局超分任务（与面板解耦）：关面板不取消，重开恢复进度 ----
  static bool _taskActive = false;
  static bool _taskDownloading = false;
  static bool _taskCancelling = false;
  static String _taskStage = '';
  static double _taskPercent = -1;
  static double _taskDownloadPct = 0;
  static int _taskElapsed = 0;
  static UpscaleResult? _taskResult;
  static String? _taskError;
  static int _sheetOpen = 0;
  // 统一超分锁令牌 + 前台服务句柄（审计 P1-7/P1-8）：
  // 与自动超分共用一把锁，取消/停止只认自己持有的。
  static int? _taskToken;
  static BackgroundGenHandle? _taskBgHandle;

  static Future<void> _releaseTask() async {
    UpscaleTaskLock.instance.release(_taskToken);
    _taskToken = null;
    final handle = _taskBgHandle;
    _taskBgHandle = null;
    await BackgroundGen.stop(handle);
  }

  /// 主页常驻进度胶囊数据源：null=无任务。关面板后靠它显示进度。
  static final ValueNotifier<
      ({String stage, double percent, String inputPath, int elapsed})?>
      taskN = ValueNotifier(null);
  static String _taskInputPath = '';
  static DateTime? _taskPublishAt;
  Timer? _syncTimer;

  void _publishTask() {
    // 节流 250ms：进度事件再密也不拖 UI 线程
    final now = DateTime.now();
    final last = _taskPublishAt;
    if (_taskActive &&
        last != null &&
        now.difference(last).inMilliseconds < 250) {
      _taskDownloading = _downloading;
      _taskStage = _stage;
      _taskPercent = _percent;
      _taskElapsed = _elapsedSec;
      return;
    }
    _taskPublishAt = now;
    _taskDownloading = _downloading;
    _taskCancelling = _cancelling;
    _taskStage = _stage;
    _taskPercent = _percent;
    _taskDownloadPct = _downloadPct;
    _taskElapsed = _elapsedSec;
    taskN.value = _taskActive
        ? (
            stage: _downloading ? '下载模型' : _stage,
            percent: _downloading ? _downloadPct : _percent,
            inputPath: _taskInputPath,
            elapsed: _elapsedSec,
          )
        : null;
  }

  void _syncFromTask() {
    if (!mounted) return;
    setState(() {
      _downloading = _taskDownloading;
      _running = _taskActive && !_taskDownloading;
      _cancelling = _taskCancelling;
      _stage = _taskStage;
      _percent = _taskPercent;
      _downloadPct = _taskDownloadPct;
      _elapsedSec = _taskElapsed;
      if (!_taskActive) {
        _running = false;
        _downloading = false;
        if (_taskResult != null && _result == null) {
          _result = _taskResult;
          _check = _taskResult!.check;
          _stage = '完成';
          _percent = 1;
          _resultElapsedSec = _taskElapsed;
        } else if (_taskError != null && _error == null) {
          _error = _taskError;
        }
      }
    });
    if (!_taskActive) _syncTimer?.cancel();
  }

  void _applySavedChoice() {
    final st = SettingsStore.instance.settings;
    _model = kUpscaleModels.firstWhere((m) => m.dirName == st.upscaleModel,
        orElse: () => kUpscaleModels.first);
    _scale = _model.scales.contains(st.upscaleScale)
        ? st.upscaleScale
        : _model.scales.first;
    _strip = st.upscaleStrip;
    _deep = st.upscaleDeep;
    _autoStrip = st.autoUpscaleStrip;
    _auto = st.autoUpscale || _autoStrip;
    _customMeta = st.customMetaEnabled;
    if (_customPos.text != st.customMetaPositive) {
      _customPos.text = st.customMetaPositive;
    }
    if (_customNeg.text != st.customMetaNegative) {
      _customNeg.text = st.customMetaNegative;
    }
  }

  @override
  void initState() {
    super.initState();
    _applySavedChoice();
    if (!SettingsStore.instance.initialized) {
      SettingsStore.instance.init().then((_) {
        if (mounted) setState(_applySavedChoice);
      });
    }
    RealsrEngine.isSupported().then((v) {
      if (mounted) setState(() => _supported = v);
    });
    _readSize();
    _refreshDownloaded();
    _sheetOpen++;
    if (_taskActive) {
      // 有任务在后台跑：恢复进度显示，取消按钮仍可主动取消
      _syncFromTask();
      _syncTimer = Timer.periodic(
          const Duration(milliseconds: 500), (_) => _syncFromTask());
    }
  }

  Future<void> _refreshDownloaded() async {
    for (final m in kUpscaleModels.where((m) => m.downloadable)) {
      final ok = await UpscaleModelStore.isDownloaded(m, m.scales.first);
      if (mounted) setState(() => _downloaded[m.dirName] = ok);
    }
  }

  Future<void> _readSize() async {
    try {
      final raf = await File(widget.inputPath).open();
      final head = await raf.read(65536);
      await raf.close();
      final size = parseImageSizeHeader(head);
      if (size != null && mounted) {
        setState(() {
          _inW = size.$1;
          _inH = size.$2;
        });
        return;
      }
      final bytes = await File(widget.inputPath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (mounted) {
        setState(() {
          _inW = frame.image.width;
          _inH = frame.image.height;
        });
      }
      frame.image.dispose();
      codec.dispose();
    } catch (_) {}
  }

  @override
  void dispose() {
    // 关面板不取消任务：超分在后台继续，完成通知+入画廊照常
    _sheetOpen--;
    _syncTimer?.cancel();
    if (!_taskActive) _downloadClient?.close(force: true);
    _elapsedTimer?.cancel();
    _sub?.cancel();
    _customPos.dispose();
    _customNeg.dispose();
    super.dispose();
  }

  void _persistCustomMeta() {
    final st = SettingsStore.instance.settings;
    st.customMetaEnabled = _customMeta;
    st.customMetaPositive = _customPos.text;
    st.customMetaNegative = _customNeg.text;
    SettingsStore.instance.save();
  }

  Future<void> _persistChoice() async {
    final st = SettingsStore.instance.settings;
    st.upscaleModel = _model.dirName;
    st.upscaleScale = _scale;
    st.upscaleStrip = _strip;
    st.upscaleDeep = _deep;
    try {
      await SettingsStore.instance.save();
      AppLog.instance
          .info('超分', '已记忆模型=${_model.label} x$_scale 擦除=$_strip 深度=$_deep');
    } catch (e) {
      AppLog.instance.error('超分', '记忆设置保存失败：$e');
    }
  }

  void _setAuto({bool? auto, bool? autoStrip}) {
    setState(() {
      if (autoStrip != null) {
        _autoStrip = autoStrip;
        if (autoStrip) _auto = true;
      }
      if (auto != null) {
        _auto = auto;
        if (!auto) _autoStrip = false;
      }
    });
    final st = SettingsStore.instance.settings;
    st.autoUpscale = _auto;
    st.autoUpscaleStrip = _autoStrip;
    SettingsStore.instance.save();
    AppLog.instance.info('超分',
        '自动超分开关 auto=$_auto autoStrip=$_autoStrip 模型=${_model.label} x$_scale');
  }

  void _selectModel(UpscaleModel m) {
    if (_busy) return;
    final forced = !m.scales.contains(_scale);
    setState(() {
      _model = m;
      if (forced) _scale = m.scales.first;
      _error = null;
    });
    _persistChoice();
    if (forced) {
      showTopToast(context, '${m.label} 仅 x${m.scales.first}，倍数已切 x$_scale');
    }
  }

  void _startElapsed() {
    _elapsedSec = 0;
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_busy) { _elapsedSec++; _publishTask(); if (mounted) setState(() {}); }
    });
  }

  Future<void> _downloadOnly(UpscaleModel m) async {
    if (_busy) return;
    setState(() {
      _downloading = true;
      _downloadPct = 0;
      _stage = '下载模型';
      _error = null;
    });
    _startElapsed();
    _downloadClient = HttpClient();
    try {
      await UpscaleModelStore.ensureDownloaded(m, m.scales.first,
          client: _downloadClient, onProgress: (p) {
        _downloadPct = p; _publishTask(); if (mounted) setState(() {});
      });
      if (mounted) {
        setState(() => _downloaded[m.dirName] = true);
        showTopToast(context, '${m.label} 已下载');
      }
    } catch (e) {
      if (mounted) {
        if (_cancelling) {
          showTopToast(context, '已取消下载');
        } else {
          setState(() {
            _error = '模型下载失败：$e';
            _errorHint = '检查网络后重试';
          });
        }
      }
    } finally {
      _downloadClient = null;
      _elapsedTimer?.cancel();
      if (mounted) {
        setState(() {
          _downloading = false;
          _cancelling = false;
        });
      }
    }
  }

  Future<void> _run() async {
    if (_busy || _taskActive) {
      showTopToast(context, '超分进行中，已忽略本次点击');
      return;
    }
    // 统一锁（审计 P1-7）：自动超分在跑时明示，不撞原生 BUSY。
    if (UpscaleTaskLock.instance.busy) {
      showTopToast(context,
          '${UpscaleTaskLock.instance.owner ?? '其他超分'}进行中，等它完成再手动超分');
      return;
    }
    final model = _model;
    final scale = _scale;
    final strip = _strip;
    final deep = _deep;
    final customMeta = _customMeta;
    final customPos = _customPos.text;
    final customNeg = _customNeg.text;
    if (_inW <= 0 || _inH <= 0) {
      setState(() {
        _error = '无法读取图片尺寸';
        _errorHint = '换一张 PNG/JPEG/WebP 再试';
      });
      return;
    }
    final check = checkUpscaleSize(_inW, _inH, scale);
    if (!check.ok) {
      setState(() {
        _error = check.reason ?? '尺寸超限';
        _errorHint = '降低倍数再试';
      });
      return;
    }
    setState(() {
      _error = null;
      _errorHint = null;
      _cancelling = false;
      _runModel = model;
      _runScale = scale;
      _runStrip = strip;
      _stage = '准备';
      _percent = -1;
    });
    final token = UpscaleTaskLock.instance.acquire('手动超分');
    if (token == null) {
      showTopToast(context,
          '${UpscaleTaskLock.instance.owner ?? '其他超分'}进行中，等它完成再手动超分');
      return;
    }
    _taskToken = token;
    _taskActive = true;
    _taskInputPath = widget.inputPath;
    _taskResult = null;
    _taskError = null;
    _taskElapsed = 0;
    _publishTask();
    _startElapsed();
    // 前台服务保活：关面板/切后台超分不被系统冻结
    if (SettingsStore.instance.settings.backgroundGenerate) {
      _taskBgHandle = await BackgroundGen.start(
          '正在超分', '${model.label} x$scale，可切到后台等待');
    }
    String? modelDirPath;
    try {
      if (model.downloadable) {
        final ready = await UpscaleModelStore.isDownloaded(model, scale);
        if (!ready) {
          setState(() {
            _downloading = true;
            _downloadPct = 0;
            _stage = '下载模型';
          });
          _downloadClient = HttpClient();
          modelDirPath = await UpscaleModelStore.ensureDownloaded(model, scale,
              client: _downloadClient, onProgress: (p) {
            _downloadPct = p; _publishTask(); if (mounted) setState(() {});
          });
          _downloadClient = null;
          if (mounted) {
            setState(() {
              _downloading = false;
              _downloaded[model.dirName] = true;
            });
          }
        } else {
          modelDirPath = (await UpscaleModelStore.dirFor(model)).path;
        }
      }
    } catch (e) {
      _downloadClient = null;
      _elapsedTimer?.cancel();
      _taskActive = false;
      _taskError = _cancelling ? null : '模型下载失败：$e';
      _publishTask();
      await _releaseTask();
      if (mounted) {
        final wasCancelling = _cancelling;
        setState(() {
          _downloading = false;
          _cancelling = false;
          if (!wasCancelling) {
            _error = '模型下载失败：$e';
            _errorHint = '检查网络后重试';
          }
        });
        if (wasCancelling) showTopToast(context, '已取消下载，原图保留');
      }
      return;
    }
    _downloading = false;
    _running = true;
    _stage = '准备';
    _percent = -1;
    _publishTask();
    if (mounted) setState(() {
      _running = true;
      _stage = '准备';
      _percent = -1;
    });
    _sub = RealsrEngine.progressStream().listen((e) {
      final raw = (e['percent'] as num?)?.toDouble() ?? -1;
      final stage = upscaleStageLabel(e['stage'] as String? ?? _stage);
      final pct = normalizePercent(raw);
      if (stage == _stage && (pct - _percent).abs() < 0.01 && pct < 1) {
        return;
      }
      _stage = stage;
      _percent = pct;
      _publishTask();
      BackgroundGen.update('正在超分',
          '$stage${pct >= 0 ? ' ${(pct * 100).round()}%' : ''}',
          progress: pct >= 0 ? (pct * 100).round() : -1);
      if (mounted) setState(() {});
    }, onError: (_) {});
    try {
      final result = await RealsrEngine.upscale(
        inputPath: widget.inputPath,
        outputPath: _outputPath,
        modelDirName: model.dirName,
        modelDirPath: modelDirPath,
        scale: scale,
        stripMetadata: strip,
        deepAntiWatermark: deep,
        customMetaEnabled: customMeta,
        customMetaPositive: customPos,
        customMetaNegative: customNeg,
      ).timeout(kUpscaleTimeout, onTimeout: () {
        // 整体超时只取消自己持有的任务（审计 P1-7）。
        if (UpscaleTaskLock.instance.isOwner(token)) {
          RealsrEngine.cancel();
        }
        throw TimeoutException(
            '超分超过 ${kUpscaleTimeout.inMinutes} 分钟未完成，已终止（原图保留）');
      });
      await _sub?.cancel();
      _elapsedTimer?.cancel();
      AppLog.instance.info('超分', '成功 ${model.label} x$scale 擦除元数据=$strip');
      if (!_doneNotified) {
        _doneNotified = true;
        widget.onDone(result, model, scale, result.stripped);
      }
      _taskActive = false;
      _taskResult = result;
      _running = false;
      _cancelling = false;
      _stage = '完成';
      _percent = 1;
      _publishTask();
      await _releaseTask();
      if (_sheetOpen == 0) {
        await BackgroundGen.notifyResult(
            '超分完成', '${model.label} x$scale，点按回到应用看图',
            imagePath: result.outputPath);
      }
      if (!mounted) return;
      var bytes = 0;
      try {
        bytes = await File(result.outputPath).length();
      } catch (_) {}
      setState(() {
        _running = false;
        _cancelling = false;
        _result = result;
        _check = result.check;
        _stage = '完成';
        _percent = 1;
        _resultElapsedSec = _elapsedSec;
        _resultBytes = bytes;
      });
      if (strip && result.check != null) {
        showTopToast(context, result.check!.summary);
      }
    } on PlatformException catch (e) {
      await _sub?.cancel();
      _elapsedTimer?.cancel();
      _taskActive = false;
      _taskError = e.code == 'CANCELLED' ? null : '超分失败：${e.message ?? e.code}';
      _running = false;
      _cancelling = false;
      _publishTask();
      await _releaseTask();
      if (_sheetOpen == 0 && e.code != 'CANCELLED') {
        await BackgroundGen.notifyResult('超分失败', _taskError ?? '');
      }
      if (!mounted) return;
      setState(() {
        _running = false;
        _cancelling = false;
      });
      if (e.code == 'CANCELLED') {
        showTopToast(context, '已取消超分，原图保留');
      } else {
        AppLog.instance.error('超分', '失败 ${e.code} ${e.message}');
        setState(() {
          _error = '超分失败：${e.message ?? e.code}';
          _errorHint = upscaleErrorHint(e.code, e.message ?? '');
        });
      }
    } catch (e) {
      await _sub?.cancel();
      _elapsedTimer?.cancel();
      _taskActive = false;
      _taskError = '超分失败：$e';
      _running = false;
      _cancelling = false;
      _publishTask();
      await _releaseTask();
      if (_sheetOpen == 0) {
        await BackgroundGen.notifyResult('超分失败', _taskError ?? '');
      }
      if (!mounted) return;
      setState(() {
        _running = false;
        _cancelling = false;
        _error = '超分失败：$e';
        _errorHint = upscaleErrorHint('', '$e');
      });
      AppLog.instance.error('超分', '失败 $e');
    }
  }

  Future<void> _cancelBusy() async {
    if (_cancelling || _taskCancelling) return;
    _cancelling = true;
    _stage = '取消中';
    _publishTask();
    if (mounted) setState(() {});
    if (_downloading) {
      _downloadClient?.close(force: true);
    } else if (UpscaleTaskLock.instance.isOwner(_taskToken)) {
      // 只取消自己持有的任务，自动超分在跑时绝不误杀（审计 P1-7）。
      await RealsrEngine.cancel();
    } else if (mounted) {
      showTopToast(context, '当前超分不是本面板的任务，未取消');
    }
  }

  Future<void> _tryClose() async {
    // 关面板不中断：任务后台继续，完成通知+入画廊；取消走底栏取消按钮
    if (_busy || _taskActive) {
      showTopToast(context, '超分继续在后台进行，完成后会通知你');
    }
    Navigator.pop(context);
  }

  void _again() {
    // 再超一版：换新输出路径，避免覆盖已入画廊的上一版文件
    final dir = File(_outputPath).parent.path;
    setState(() {
      _result = null;
      _check = null;
      _taskResult = null;
      _taskError = null;
      _doneNotified = false;
      _error = null;
      _outputPath =
          '$dir/${upscaleOutputName('sr', DateTime.now().microsecondsSinceEpoch, _inW ^ _inH)}';
    });
  }

  String get _estimateText {
    if (_inW <= 0) return '读取尺寸中…';
    final (lo, hi) = estimateUpscaleRange(_inW, _inH, _scale,
        strip: _strip, deep: _deep, speedFactor: _model.speedFactor);
    final mb = estimateOutputMb(_inW, _inH, _scale);
    return '约 $lo–$hi 秒 · 输出约 ${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  }

  String get _autoSummary {
    if (!_auto) return '关';
    return _autoStrip ? '开 · 同时擦除' : '开';
  }

  String get _advancedSummary {
    if (!_customMeta) return '关';
    final pos = _customPos.text.trim();
    return pos.isEmpty ? '开' : '开 · $pos';
  }

  @override
  Widget build(BuildContext context) {
    final sizeCheck =
        (_inW > 0 && _inH > 0) ? checkUpscaleSize(_inW, _inH, _scale) : null;
    return PopScope(
      canPop: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _header(),
          const SizedBox(height: 10),
          _summaryCard(sizeCheck),
          const SizedBox(height: 10),
          Flexible(
            child: SingleChildScrollView(
              child: _busy
                  ? _progressCard()
                  : _result != null
                      ? _doneBody()
                      : _formBody(sizeCheck),
            ),
          ),
          if (_error != null && !_busy) _errorBar(),
          const SizedBox(height: 10),
          _footer(sizeCheck),
        ]),
      ),
    );
  }

  Widget _header() {
    return Row(children: [
      const Text('超分放大',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(width: 8),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: _blue.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text('本地运行 · 不耗 Anlas',
            style: TextStyle(
                fontSize: 11.5, fontWeight: FontWeight.w600, color: _blueDark)),
      ),
      const Spacer(),
      IconButton(
        icon: const Icon(Icons.close, size: 22),
        tooltip: '关闭',
        onPressed: _tryClose,
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      ),
    ]);
  }

  Widget _summaryCard(UpscaleSizeCheck? sizeCheck) {
    final outW = _inW * _scale;
    final outH = _inH * _scale;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(AppRadius.xl),
      ),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Image.file(File(widget.inputPath),
              width: 44,
              height: 60,
              fit: BoxFit.cover,
              cacheWidth: 160,
              errorBuilder: (_, __, ___) => Container(
                  width: 44,
                  height: 60,
                  color: AppColors.separator,
                  child: const Icon(Icons.image_outlined, size: 20))),
        ),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              _inW > 0 ? '$_inW×$_inH → $outW×$outH（x$_scale）' : '读取图片尺寸中…',
              style:
                  const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
                '${_model.label} · $_estimateText${_model.speedFactor >= 6 ? ' · 重模型，慢且吃性能，可关面板后台等' : ''}',
                style: TextStyle(fontSize: 12.5, color: _gray)),
            if (widget.alreadyUpscaledLabel != null) ...[
              const SizedBox(height: 2),
              Text('这张已是超分副本（${widget.alreadyUpscaledLabel}），再超收益低',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.warnText)),
            ],
            if (sizeCheck != null && !sizeCheck.ok) ...[
              const SizedBox(height: 2),
              Text(sizeCheck.reason ?? '尺寸超限',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.warnText)),
            ],
          ]),
        ),
      ]),
    );
  }

  Widget _sectionTitle(String text, {String? trailing}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Text(text,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        if (trailing != null) ...[
          const Spacer(),
          Text(trailing, style: TextStyle(fontSize: 12, color: _gray)),
        ],
      ]),
    );
  }

  Widget _formBody(UpscaleSizeCheck? sizeCheck) {
    final unsupported = _supported == false;
    final customUsable = _strip || _autoStrip;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (unsupported)
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: AppColors.warnText.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadius.xl),
          ),
          child: Text('当前设备不支持本地超分（需要 arm64 设备）',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.warnText)),
        ),
      _sectionTitle('模型', trailing: '选择会记住，自动超分共用'),
      Container(
        decoration: BoxDecoration(
          color: AppColors.cardSolid,
          borderRadius: BorderRadius.circular(AppRadius.xl),
          border: Border.all(color: AppColors.separator),
        ),
        child: Column(children: [
          for (var i = 0; i < kUpscaleModels.length; i++) ...[
            if (i > 0)
              Divider(height: 1, indent: 16, color: AppColors.separator),
            _modelRow(kUpscaleModels[i]),
          ],
        ]),
      ),
      const SizedBox(height: 14),
      _sectionTitle('倍数',
          trailing: _model.scales.length == 1
              ? '该模型仅 x${_model.scales.first}'
              : null),
      Row(children: [
        for (final s in [2, 3, 4]) ...[
          Expanded(child: _scaleChip(s)),
          if (s != 4) const SizedBox(width: 10),
        ],
      ]),
      const SizedBox(height: 14),
      _sectionTitle('本次超分'),
      Container(
        decoration: BoxDecoration(
          color: AppColors.cardSolid,
          borderRadius: BorderRadius.circular(AppRadius.xl),
          border: Border.all(color: AppColors.separator),
        ),
        child: Column(children: [
          SettingSwitchRow(
            title: '擦除元数据',
            subtitle: '原图保留不动，超分副本擦除提示词/种子/隐写',
            value: _strip,
            onChanged: (v) {
              setState(() => _strip = v);
              _persistChoice();
            },
          ),
          settingDivider,
          SettingSwitchRow(
            title: '深度抗水印',
            subtitle: _strip ? '清掉 LSB 隐写残留，默认开' : '先开启上方擦除元数据',
            value: _deep,
            onChanged: _strip
                ? (v) {
                    setState(() => _deep = v);
                    _persistChoice();
                  }
                : null,
          ),
        ]),
      ),
      const SizedBox(height: 14),
      _foldHeader('自动超分（长期）', _autoSummary, _autoExpanded,
          () => setState(() => _autoExpanded = !_autoExpanded)),
      if (_autoExpanded) ...[
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: AppColors.cardSolid,
            borderRadius: BorderRadius.circular(AppRadius.xl),
            border: Border.all(color: AppColors.separator),
          ),
          child: Column(children: [
            SettingSwitchRow(
              title: '生成后自动超分',
              subtitle: '按当前模型 $_estimateText，每张多占一份存储',
              value: _auto,
              onChanged: (v) => _setAuto(auto: v),
            ),
            settingDivider,
            SettingSwitchRow(
              title: '自动超分时擦除元数据',
              subtitle: _auto ? '副本擦除，原图保留' : '先开启上方自动超分',
              value: _autoStrip,
              onChanged: _auto ? (v) => _setAuto(autoStrip: v) : null,
            ),
          ]),
        ),
      ],
      const SizedBox(height: 14),
      _foldHeader('高级：擦除后提示词', _advancedSummary, _advancedExpanded,
          () => setState(() => _advancedExpanded = !_advancedExpanded)),
      if (_advancedExpanded) ...[
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.cardSolid,
            borderRadius: BorderRadius.circular(AppRadius.xl),
            border: Border.all(color: AppColors.separator),
          ),
          child: Column(children: [
            SettingSwitchRow(
              title: '擦除后写入自定义提示词',
              subtitle: customUsable ? '擦除干净后写入下方内容' : '本次擦除与自动擦除都关着，开启任一后可用',
              value: _customMeta,
              onChanged: customUsable
                  ? (v) {
                      setState(() => _customMeta = v);
                      _persistCustomMeta();
                    }
                  : null,
            ),
            if (_customMeta && customUsable) ...[
              const SizedBox(height: 8),
              TextField(
                controller: _customPos,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                    labelText: '正面提示词', border: OutlineInputBorder()),
                onChanged: (_) => _persistCustomMeta(),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _customNeg,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                    labelText: '负面提示词', border: OutlineInputBorder()),
                onChanged: (_) => _persistCustomMeta(),
              ),
            ],
          ]),
        ),
      ],
      const SizedBox(height: 6),
    ]);
  }

  Widget _foldHeader(
      String title, String summary, bool expanded, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.xl),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(AppRadius.xl),
        ),
        child: Row(children: [
          Expanded(
            child: Text(title,
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          ),
          Flexible(
            child: Text(summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: _gray)),
          ),
          const SizedBox(width: 4),
          Icon(expanded ? Icons.expand_less : Icons.expand_more,
              size: 20, color: _gray),
        ]),
      ),
    );
  }

  Widget _modelRow(UpscaleModel m) {
    final selected = m.dirName == _model.dirName;
    final downloaded = !m.downloadable || (_downloaded[m.dirName] ?? false);
    return Semantics(
      button: true,
      selected: selected,
      label: '${m.label}，${m.desc}',
      child: InkWell(
        onTap: () => _selectModel(m),
        child: Container(
          constraints: const BoxConstraints(minHeight: 54),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color:
                selected ? _blue.withValues(alpha: 0.07) : Colors.transparent,
          ),
          child: Row(children: [
            Icon(selected ? Icons.check_circle : Icons.circle_outlined,
                size: 21, color: selected ? _blue : _gray),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(m.label,
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w600,
                            color: _ink)),
                    const SizedBox(height: 1),
                    Text(m.desc,
                        style:
                            TextStyle(fontSize: 12, height: 1.3, color: _gray)),
                  ]),
            ),
            const SizedBox(width: 8),
            if (m.downloadable && !downloaded)
              TextButton.icon(
                onPressed: () => _downloadOnly(m),
                icon: const Icon(Icons.download, size: 17),
                label: Text(m.downloadSizeLabel,
                    style: const TextStyle(fontSize: 12.5)),
                style: TextButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
              )
            else if (m.downloadable)
              Text('已下载', style: TextStyle(fontSize: 12, color: _gray)),
          ]),
        ),
      ),
    );
  }

  Widget _scaleChip(int s) {
    final enabled = _model.scales.contains(s);
    final selected = _scale == s;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: 'x$s${enabled ? '' : '，该模型不支持'}',
      child: InkWell(
        onTap: enabled
            ? () {
                setState(() => _scale = s);
                _persistChoice();
              }
            : null,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Opacity(
          opacity: enabled ? 1 : 0.38,
          child: Container(
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? _blue : _card,
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            child: Text('x$s',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: selected ? Colors.white : _ink)),
          ),
        ),
      ),
    );
  }

  Widget _progressCard() {
    final stages = ['准备', '放大', if (_runStrip) '擦除', '检测'];
    final cur = _downloading ? -1 : stages.indexOf(_stage);
    final pct = _downloading ? _downloadPct : _percent;
    final remaining = (!_downloading && pct > 0.05 && pct < 1)
        ? (_elapsedSec / pct - _elapsedSec).round()
        : null;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(AppRadius.xl),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: Image.file(File(widget.inputPath),
                width: 40,
                height: 54,
                fit: BoxFit.cover,
                cacheWidth: 140,
                errorBuilder: (_, __, ___) => Container(
                    width: 40, height: 54, color: AppColors.separator)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  _downloading
                      ? '下载模型中'
                      : '${_runModel?.label ?? _model.label} x$_runScale 放大中',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(
                  '已用 $_elapsedSec 秒${remaining != null ? ' · 约还需 $remaining 秒' : ''}',
                  style: TextStyle(fontSize: 12.5, color: _gray)),
            ]),
          ),
          Text(pct >= 0 ? '${(pct * 100).round()}%' : '…',
              style: TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w700, color: _blueDark)),
        ]),
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: pct >= 0 ? pct.clamp(0.0, 1.0) : null,
            minHeight: 8,
            backgroundColor: AppColors.separator,
            color: _blue,
          ),
        ),
        if (!_downloading) ...[
          const SizedBox(height: 14),
          Row(children: [
            for (var i = 0; i < stages.length; i++) ...[
              Expanded(
                child: Column(children: [
                  Icon(
                    i < cur
                        ? Icons.check_circle
                        : i == cur
                            ? Icons.radio_button_checked
                            : Icons.circle_outlined,
                    size: 18,
                    color: i <= cur ? _blue : _gray,
                  ),
                  const SizedBox(height: 3),
                  Text(stages[i],
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              i == cur ? FontWeight.w700 : FontWeight.w500,
                          color: i == cur ? _ink : _gray)),
                ]),
              ),
              if (i != stages.length - 1)
                Container(
                    width: 18,
                    height: 2,
                    margin: const EdgeInsets.only(bottom: 18),
                    color: i < cur ? _blue : AppColors.separator),
            ],
          ]),
        ],
        const SizedBox(height: 6),
        Text('请勿关闭面板；取消后原图保留', style: TextStyle(fontSize: 12, color: _gray)),
      ]),
    );
  }

  Widget _doneBody() {
    final r = _result!;
    final fmt = SettingsStore.instance.settings.exportFormat.toUpperCase();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      CompareView(
        originalPath: widget.inputPath,
        upscaledPath: r.outputPath,
        scaleLabel: 'x$_runScale',
        aspectRatio: _inH > 0 ? _inW / _inH : 832 / 1216,
      ),
      const SizedBox(height: 8),
      Text('拖分割线对比，点右下角放大看细节', style: TextStyle(fontSize: 12, color: _gray)),
      const SizedBox(height: 10),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(AppRadius.xl),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              '完成：${r.width}×${r.height} · ${(_resultBytes / 1048576).toStringAsFixed(1)} MB · 用时 $_resultElapsedSec 秒',
              style:
                  const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 3),
          Text(
              '${_runModel?.label ?? _model.label} x$_runScale · ${r.stripped ? '元数据已擦除' : '保留元数据'} · 保存格式 $fmt（设置里的全局导出格式）',
              style: TextStyle(fontSize: 12.5, color: _gray)),
        ]),
      ),
      if (_check != null) ...[
        const SizedBox(height: 10),
        _checkCard(_check!),
      ],
    ]);
  }

  Widget _checkCard(MetadataCheck check) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(AppRadius.xl),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(check.passed ? Icons.verified : Icons.warning_amber,
              size: 18, color: check.passed ? _blueDark : AppColors.warnText),
          const SizedBox(width: 6),
          Expanded(
            child: Text(check.summary,
                style: const TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 6),
        for (final item in check.items)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(item,
                style: TextStyle(fontSize: 12, height: 1.35, color: _gray)),
          ),
      ]),
    );
  }

  Widget _errorBar() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppColors.warnText.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.xl),
      ),
      child: Row(children: [
        Icon(Icons.error_outline, size: 19, color: AppColors.warnText),
        const SizedBox(width: 8),
        Expanded(
          child: Text(_errorHint == null ? _error! : '${_error!}。$_errorHint',
              style: TextStyle(
                  fontSize: 12.5,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: AppColors.warnText)),
        ),
        TextButton(
          onPressed: _result == null ? _run : null,
          child: const Text('重试'),
        ),
      ]),
    );
  }

  Widget _footer(UpscaleSizeCheck? sizeCheck) {
    if (_busy) {
      final pct = _downloading ? _downloadPct : _percent;
      return Row(children: [
        Expanded(
          child: Text(
              _cancelling
                  ? '取消中…'
                  : '${_downloading ? '下载模型' : _stage}${pct >= 0 ? ' ${(pct * 100).round()}%' : ''} · 已用 $_elapsedSec 秒',
              style: TextStyle(fontSize: 13, color: _gray)),
        ),
        OutlinedButton(
          onPressed: _cancelling ? null : _cancelBusy,
          style: OutlinedButton.styleFrom(
              minimumSize: const Size(96, 48),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg))),
          child: const Text('取消'),
        ),
      ]);
    }
    if (_result != null) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: () async {
                try {
                  await SaveExport.saveToGallery(_result!.outputPath,
                      format: SettingsStore.instance.settings.exportFormat,
                      quality: SettingsStore.instance.settings.exportQuality);
                  if (mounted) showTopToast(context, '已保存到相册');
                } catch (e) {
                  if (mounted) {
                    showErrorToast(context, '保存失败：$e', next: '检查存储空间后重试');
                  }
                }
              },
              icon: const Icon(Icons.save_alt, size: 18),
              label: const Text('保存到相册'),
              style: FilledButton.styleFrom(
                  backgroundColor: _blue,
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.lg))),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () async {
                try {
                  final done = await SaveExport.exportFile(_result!.outputPath,
                      format: SettingsStore.instance.settings.exportFormat,
                      quality: SettingsStore.instance.settings.exportQuality);
                  if (mounted && done) showTopToast(context, '已导出');
                } catch (e) {
                  if (mounted) {
                    showErrorToast(context, '导出失败：$e', next: '检查存储空间后重试');
                  }
                }
              },
              icon: const Icon(Icons.ios_share, size: 18),
              label: const Text('导出到…'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.lg))),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _again,
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.lg))),
              child: const Text('再超一版'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton(
              onPressed: () => Navigator.pop(context),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.lg))),
              child: const Text('完成'),
            ),
          ),
        ]),
      ]);
    }
    final unsupported = _supported == false;
    final sizeUnknown = _inW <= 0 || _inH <= 0;
    final overLimit = sizeCheck != null && !sizeCheck.ok;
    final needDownload =
        _model.downloadable && !(_downloaded[_model.dirName] ?? false);
    final canRun = !unsupported && !sizeUnknown && !overLimit;
    final label = unsupported
        ? '设备不支持本地超分'
        : sizeUnknown
            ? '读取尺寸中…'
            : overLimit
                ? '尺寸超限，降低倍数'
                : needDownload
                    ? '下载模型（${_model.downloadSizeLabel}）并开始超分'
                    : '开始超分 x$_scale';
    return FilledButton(
      onPressed: canRun ? _run : null,
      style: FilledButton.styleFrom(
          backgroundColor: _blue,
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg))),
      child: Text(label,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
    );
  }
}

Future<void> showUpscaleSheet(
  BuildContext context, {
  required String inputPath,
  required String outputPath,
  String? alreadyUpscaledLabel,
  required void Function(
          UpscaleResult result, UpscaleModel model, int scale, bool stripped)
      onDone,
}) {
  return showFrostedPanel(
    context,
    opaque: true,
    dragToClose: true,
    builder: (context) => UpscaleSheet(
      inputPath: inputPath,
      outputPath: outputPath,
      alreadyUpscaledLabel: alreadyUpscaledLabel,
      onDone: onDone,
    ),
  );
}
