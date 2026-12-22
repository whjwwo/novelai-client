import 'dart:async';
import 'dart:io';

import 'app_log.dart';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_settings.dart';
import 'compare.dart';
import 'metadata_guard.dart';
import 'save_export.dart';
import 'theme.dart';
import 'upscale_logic.dart';

Color get _blue => AppColors.blue; // getter：随深浅色板切换，不快照
Color get _blueDark => AppColors.blueDeep; // getter：随深浅色板切换，不快照
Color get _ink => AppColors.ink; // getter：随深浅色板切换，不快照
Color get _gray => AppColors.ink2; // getter：随深浅色板切换，不快照
Color get _card => AppColors.fillSolid; // getter：随深浅色板切换，不快照

class UpscaleModel {
  final String dirName; // assets/realsr 下的模型目录名
  final String label;
  final List<int> scales;
  final String desc;
  const UpscaleModel(this.dirName, this.label, this.scales, this.desc);
}

const List<UpscaleModel> kUpscaleModels = [
  UpscaleModel('models-Real-ESRGANv3-anime', 'v3-anime（推荐）', [2, 3, 4],
      '动漫图通用，x2/x3/x4，速度与画质均衡'),
  UpscaleModel('models-Real-ESRGAN-anime', 'anime', [4],
      '旧版动漫模型，仅 x4，线条更锐但更慢'),
  UpscaleModel('models-RealeSR-general-v3', 'general-v3', [4],
      '通用/写实向，仅 x4，照片类更合适'),
];

class UpscaleResult {
  final String outputPath;
  final int width;
  final int height;
  final bool stripped;
  final String verifyReport;

  /// 擦除后检测结果（未擦除时为 null）。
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

/// RealSR 原生引擎通道封装。
/// 协议见 docs/realsr-native.md；二进制以 jniLibs lib*.so 形式从
/// nativeLibraryDir 执行，模型首次释放到 filesDir。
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

  /// 进度事件：{stage, percent(-1 未知), message}
  static Stream<Map<dynamic, dynamic>> progressStream() =>
      _progress.receiveBroadcastStream().map(
            (e) => (e as Map).cast<dynamic, dynamic>(),
          );

  static Future<UpscaleResult> upscale({
    required String inputPath,
    required String outputPath,
    required String modelDirName,
    required int scale,
    required bool stripMetadata,
    required bool deepAntiWatermark,
    bool customMetaEnabled = false,
    String customMetaPositive = '',
    String customMetaNegative = '',
  }) async {
    // 输入校验：格式魔数 + 输出尺寸上限，拦在引擎之前（防 OOM/磁盘爆）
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
        scale: scale,
        stripMetadata: stripMetadata,
        deepAntiWatermark: deepAntiWatermark,
        customMetaEnabled: customMetaEnabled,
        customMetaPositive: customMetaPositive,
        customMetaNegative: customMetaNegative,
      );
    } catch (_) {
      // 失败/取消清理半成品，避免孤儿文件占空间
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
      'scale': scale,
      'stripMetadata': stripMetadata,
      'deepAntiWatermark': deepAntiWatermark,
    });
    if (res == null) throw Exception('超分引擎无响应');
    var stripped = res['stripped'] == true;
    var report = res['verifyReport'] as String? ?? '';
    MetadataCheck? check;
    if (stripMetadata) {
      // 擦除后检测：正面/负面/EXIF/Stealth 残留扫描，残留自动重试剔除；
      // 自定义擦除后提示词在此写入，检测区分原始残留与自定义内容。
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

/// 超分面板：选模型/倍数/擦除开关，显示输出尺寸与分段进度。
/// 完成后通过 onDone 回传结果（调用方负责入画廊）。
class UpscaleSheet extends StatefulWidget {
  final String inputPath;
  final String outputPath;
  final void Function(
          UpscaleResult result, UpscaleModel model, int scale, bool stripped)
      onDone;
  const UpscaleSheet({
    super.key,
    required this.inputPath,
    required this.outputPath,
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
  // 生图后自动超分（层级开关，持久化于设置；模型/倍率/深度与本面板共用）
  bool _auto = false;
  bool _autoStrip = false;
  // 自定义擦除后提示词（开关 + 正面/负面自由填写，持久化）
  bool _customMeta = false;
  final TextEditingController _customPos = TextEditingController();
  final TextEditingController _customNeg = TextEditingController();
  MetadataCheck? _check;
  bool _running = false;
  bool _cancelling = false;
  bool? _supported;
  String _stage = '';
  double _percent = -1;
  int _inW = 0;
  int _inH = 0;
  StreamSubscription<Map<dynamic, dynamic>>? _sub;
  UpscaleResult? _result;
  bool _doneNotified = false;

  void _applySavedChoice() {
    // 面板与自动超分共用同一份模型/倍率/擦除/深度设置，改哪边都同步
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
    // 若面板赶在设置加载完成前打开，先读到的是默认值；
    // 加载完再套一次记忆选择，避免「每次打开回默认」。
    if (!SettingsStore.instance.initialized) {
      SettingsStore.instance.init().then((_) {
        if (mounted) setState(_applySavedChoice);
      });
    }
    RealsrEngine.isSupported().then((v) {
      if (mounted) setState(() => _supported = v);
    });
    _readSize();
  }

  Future<void> _readSize() async {
    try {
      // 只读文件头解析尺寸，不全图解码（大图省内存）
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
      final codec = await ui.instantiateImageCodec(bytes,
          targetWidth: 1, targetHeight: 1);
      codec.dispose();
    } catch (_) {}
  }

  @override
  void dispose() {
    // 面板关闭但任务在跑：取消引擎，避免孤儿进程/文件；
    // 若恰好已完成，onDone 已在 _run 内先行通知入画廊。
    if (_running) {
      RealsrEngine.cancel();
    }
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

  /// 层级联动：开「自动超分并擦除」自动开「自动超分」；
  /// 关「自动超分」连带关擦除；关擦除保留自动超分（不擦除）。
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

  Future<void> _run() async {
    if (_running) return;
    // 快照本次参数：运行中改 chip 不影响本次结果标记
    final model = _model;
    final scale = _scale;
    final strip = _strip;
    final deep = _deep;
    final customMeta = _customMeta;
    final customPos = _customPos.text;
    final customNeg = _customNeg.text;
    if (_inW > 0) {
      final check = checkUpscaleSize(_inW, _inH, scale);
      if (!check.ok) {
        showTopToast(context, check.reason ?? '输出尺寸过大');
        return;
      }
    }
    setState(() {
      _running = true;
      _cancelling = false;
      _stage = '准备';
      _percent = -1;
    });
    _sub = RealsrEngine.progressStream().listen((e) {
      if (!mounted) return;
      final raw = (e['percent'] as num?)?.toDouble() ?? -1;
      final stage = e['stage'] as String? ?? _stage;
      // 原生层 percent 为 0-100（-1 未知），归一化到 0-1
      final pct = normalizePercent(raw);
      // 节流：阶段变化或进度变化>=1% 才重建面板，防高频事件整页 rebuild
      if (stage == _stage && (pct - _percent).abs() < 0.01 && pct < 1) {
        return;
      }
      setState(() {
        _stage = stage;
        _percent = pct;
      });
    }, onError: (_) {});
    try {
      final result = await RealsrEngine.upscale(
        inputPath: widget.inputPath,
        outputPath: widget.outputPath,
        modelDirName: model.dirName,
        scale: scale,
        stripMetadata: strip,
        deepAntiWatermark: deep,
        customMetaEnabled: customMeta,
        customMetaPositive: customPos,
        customMetaNegative: customNeg,
      );
      await _sub?.cancel();
      AppLog.instance.info('超分', '成功 ${model.label} x$scale 擦除元数据=$strip');
      // P0-1：传实际检测结果 result.stripped，不是开关值；
      // 面板已关闭也要通知入画廊，避免结果成孤儿。
      if (!_doneNotified) {
        _doneNotified = true;
        widget.onDone(result, model, scale, result.stripped);
      }
      if (!mounted) return;
      setState(() {
        _running = false;
        _cancelling = false;
        _result = result;
        _check = result.check;
        _stage = '完成';
        _percent = 1;
      });
      if (strip && result.check != null) {
        showTopToast(context, result.check!.summary);
      }
    } on PlatformException catch (e) {
      await _sub?.cancel();
      if (!mounted) return;
      setState(() { _running = false; _cancelling = false; });
      AppLog.instance.error('超分', '失败 ${e.code} ${e.message}');
      showErrorToast(context, '超分失败：${e.message ?? e.code}', next: '换个模型或倍率再试');
    } catch (e) {
      await _sub?.cancel();
      if (!mounted) return;
      setState(() { _running = false; _cancelling = false; });
      AppLog.instance.error('超分', '失败 $e');
      showErrorToast(context, '超分失败：$e', next: '换个模型或倍率再试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final outW = _inW * _scale;
    final outH = _inH * _scale;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                const Text('超分放大',
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3)),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: _card,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text('RealSR 本地引擎',
                      style: TextStyle(color: _gray, fontSize: 12)),
                ),
              ]),
              if (_inW > 0) ...[
                const SizedBox(height: 5),
                Text(
                    '$_inW×$_inH → $outW×$outH · 预计约 ${estimateUpscaleSeconds(_inW, _inH, _scale, strip: _strip, deep: _deep)} 秒',
                    style: TextStyle(
                        color: _blueDark,
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()])),
                if (!checkUpscaleSize(_inW, _inH, _scale).ok)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(checkUpscaleSize(_inW, _inH, _scale).reason ?? '',
                        style: TextStyle(
                            color: AppColors.warnText, fontSize: 12)),
                  ),
              ],
              const SizedBox(height: 14),
              if (_supported == false)
                Container(
                  padding: const EdgeInsets.all(AppSpace.cardPad),
                  decoration: BoxDecoration(
                    color: _card,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                  ),
                  child: Text(
                    '当前设备不支持本地超分（需要 arm64 设备）。',
                    style: TextStyle(color: _gray, fontSize: 13.5),
                  ),
                )
              else if (_result != null) ...[
                CompareView(
                  originalPath: widget.inputPath,
                  upscaledPath: _result!.outputPath,
                  scaleLabel: 'x$_scale',
                  aspectRatio: _inH > 0 ? _inW / _inH : 832 / 1216,
                ),
                const SizedBox(height: 8),
                Text('左右拖动分割线查看细节差异',
                    style: TextStyle(color: _gray, fontSize: 12.5)),
                if (_check != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: _check!.passed
                          ? _blue.withOpacity(0.06)
                          : AppColors.orange.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                          color: _check!.passed
                              ? _blue.withOpacity(0.18)
                              : AppColors.orange.withOpacity(0.35),
                          width: 0.5),
                    ),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(
                                _check!.passed
                                    ? Icons.verified_outlined
                                    : Icons.warning_amber_outlined,
                                size: 17,
                                color: _check!.passed
                                    ? _blueDark
                                    : AppColors.warnText),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(_check!.summary,
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: _check!.passed
                                          ? _blueDark
                                          : AppColors.warnText)),
                            ),
                            if (!_check!.passed)
                              GestureDetector(
                                onTap: () async {
                                  final c = await MetadataGuard.enforce(
                                    path: _result!.outputPath,
                                    customEnabled: _customMeta,
                                    customPositive: _customPos.text,
                                    customNegative: _customNeg.text,
                                  );
                                  if (mounted) {
                                    setState(() => _check = c);
                                    showTopToast(context, c.summary);
                                  }
                                },
                                child: Text('重试擦除',
                                    style: TextStyle(
                                        color: _blueDark,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600)),
                              ),
                          ]),
                          const SizedBox(height: 4),
                          for (final item in _check!.items)
                            Text('· $item',
                                style: TextStyle(
                                    color: _gray, fontSize: 12, height: 1.4)),
                        ]),
                  ),
                ],
                const SizedBox(height: 12),
                Row(children: [
                  const Text('保存格式',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(width: 12),
                  for (final f in ['png', 'jpg', 'webp'])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: _chip(
                        f.toUpperCase(),
                        SettingsStore.instance.settings.exportFormat == f,
                        () async {
                          SettingsStore.instance.settings.exportFormat = f;
                          await SettingsStore.instance.save();
                          if (mounted) setState(() {});
                        },
                      ),
                    ),
                  if (SettingsStore.instance.settings.exportFormat != 'png')
                    Expanded(
                      child: Row(children: [
                        Text('质量',
                            style: TextStyle(color: _gray, fontSize: 12.5)),
                        Expanded(
                          child: Slider(
                            value: SettingsStore.instance.settings.exportQuality
                                .toDouble(),
                            min: 50,
                            max: 100,
                            divisions: 50,
                            activeColor: _blue,
                            onChanged: (v) {
                              SettingsStore.instance.settings.exportQuality =
                                  v.round();
                              setState(() {});
                            },
                            onChangeEnd: (_) => SettingsStore.instance.save(),
                          ),
                        ),
                        Text('${SettingsStore.instance.settings.exportQuality}',
                            style: TextStyle(
                                color: _blueDark, fontSize: 12.5)),
                      ]),
                    ),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: _blue,
                          minimumSize: const Size.fromHeight(46),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.lg))),
                      onPressed: () async {
                        try {
                          await SaveExport.saveToGallery(_result!.outputPath,
                              format:
                                  SettingsStore.instance.settings.exportFormat,
                              quality: SettingsStore
                                  .instance.settings.exportQuality);
                          if (mounted) showTopToast(context, '已保存到相册');
                        } catch (e) {
                          if (mounted) showErrorToast(context, '保存失败：$e', next: '检查存储空间后重试');
                        }
                      },
                      child: const Text('保存到相册'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(46),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.lg))),
                      onPressed: () async {
                        try {
                          final done = await SaveExport.exportFile(
                              _result!.outputPath,
                              format:
                                  SettingsStore.instance.settings.exportFormat,
                              quality: SettingsStore
                                  .instance.settings.exportQuality);
                          if (mounted && done) showTopToast(context, '已导出');
                        } catch (e) {
                          if (mounted) showErrorToast(context, '导出失败：$e', next: '检查存储空间后重试');
                        }
                      },
                      child: const Text('导出到…'),
                    ),
                  ),
                ]),
                const SizedBox(height: 10),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.lg))),
                  onPressed: () => Navigator.pop(context),
                  child: const Text('完成'),
                ),
              ] else ...[
                Text('模型',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _gray)),
                const SizedBox(height: 7),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(spacing: 7, runSpacing: 7, children: [
                    for (final m in kUpscaleModels)
                      _chip(m.label, m == _model, _running ? null : () {
                        setState(() {
                          _model = m;
                          if (!m.scales.contains(_scale)) {
                            _scale = m.scales.first;
                          }
                        });
                        _persistChoice();
                      }),
                  ]),
                ),
                const SizedBox(height: 6),
                Text(_model.desc, style: TextStyle(color: _gray, fontSize: 12)),
                const SizedBox(height: 14),
                Row(children: [
                  Text('倍数',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _gray)),
                  const SizedBox(width: 10),
                  for (final s in [2, 3, 4])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: _chip(
                        'x$s',
                        _scale == s,
                        _model.scales.contains(s) && !_running
                            ? () {
                                setState(() => _scale = s);
                                _persistChoice();
                              }
                            : null,
                      ),
                    ),
                ]),
                const SizedBox(height: 14),
                Container(
                  decoration: BoxDecoration(
                    color: _card,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                  ),
                  child: Column(children: [
                    SettingSwitchRow(
                      compact: true,
                      title: '擦除元数据',
                      subtitle: '正面、负面、EXIF、Stealth 隐写全擦，擦后自动检测；原图保留',
                      value: _strip,
                      onChanged: _running
                          ? null
                          : (v) {
                              setState(() => _strip = v);
                              _persistChoice();
                            },
                    ),
                    const Padding(
                      padding: EdgeInsets.only(left: 16),
                      child: Divider(height: 0.5, thickness: 0.5),
                    ),
                    SettingSwitchRow(
                      compact: true,
                      title: '深度去水印',
                      subtitle: '默认开：微裁剪重采样 + 感知抖动，可能轻微糊化/色偏；关掉画质更原样',
                      value: _deep,
                      onChanged: _running || !_strip
                          ? null
                          : (v) {
                              setState(() => _deep = v);
                              _persistChoice();
                            },
                    ),
                  ]),
                ),
                const SizedBox(height: 14),
                // 生图后自动超分：层级开关，沿用上方模型/倍率/深度设置
                Container(
                  decoration: BoxDecoration(
                    color: _blue.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border:
                        Border.all(color: _blue.withOpacity(0.14), width: 0.5),
                  ),
                  child: Column(children: [
                    SettingSwitchRow(
                      compact: true,
                      title: '生图完自动超分',
                      subtitle: '每次生成完成自动按上方模型 x$_scale 超分入画廊',
                      value: _auto,
                      onChanged: _running ? null : (v) => _setAuto(auto: v),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(left: 16),
                      child: Divider(height: 0.5, thickness: 0.5),
                    ),
                    SettingSwitchRow(
                      compact: true,
                      title: '生图完自动超分并擦除元数据',
                      subtitle: '含负面与 Stealth 隐写，擦后自动检测；原图保留',
                      value: _autoStrip,
                      onChanged:
                          _running ? null : (v) => _setAuto(autoStrip: v),
                    ),
                  ]),
                ),
                const SizedBox(height: 14),
                // 自定义擦除后提示词：开关 + 正面/负面自由填写
                Container(
                  decoration: BoxDecoration(
                    color: _card,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                  ),
                  child: Column(children: [
                    SettingSwitchRow(
                      compact: true,
                      title: '自定义擦除后提示词',
                      subtitle: '擦除（含负面）后写入下方内容，读图工具看到的是它；关闭则纯擦除',
                      value: _customMeta,
                      onChanged: _running
                          ? null
                          : (v) {
                              setState(() => _customMeta = v);
                              _persistCustomMeta();
                            },
                    ),
                    if (_customMeta) ...[
                      const Padding(
                        padding: EdgeInsets.only(left: 16),
                        child: Divider(height: 0.5, thickness: 0.5),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                        child: TextField(
                          controller: _customPos,
                          enabled: !_running,
                          minLines: 1,
                          maxLines: 3,
                          style: const TextStyle(fontSize: 13),
                          decoration: const InputDecoration(
                            labelText: '擦除后正面显示',
                            hintText: '自由填写提示词或符号，如 ★',
                            isDense: true,
                            border: OutlineInputBorder(
                                borderRadius:
                                    BorderRadius.all(Radius.circular(AppRadius.chip))),
                          ),
                          onChanged: (_) => _persistCustomMeta(),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                        child: TextField(
                          controller: _customNeg,
                          enabled: !_running,
                          minLines: 1,
                          maxLines: 3,
                          style: const TextStyle(fontSize: 13),
                          decoration: const InputDecoration(
                            labelText: '擦除后负面显示',
                            hintText: '自由填写提示词或符号',
                            isDense: true,
                            border: OutlineInputBorder(
                                borderRadius:
                                    BorderRadius.all(Radius.circular(AppRadius.chip))),
                          ),
                          onChanged: (_) => _persistCustomMeta(),
                        ),
                      ),
                    ],
                  ]),
                ),
                const SizedBox(height: 14),
                if (_running) ...[
                  LinearProgressIndicator(
                    value: _percent >= 0 ? _percent.clamp(0, 1) : null,
                    minHeight: 6,
                    backgroundColor: _card,
                    color: _blue,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _percent >= 0
                          ? '$_stage · ${(_percent * 100).toStringAsFixed(0)}%'
                          : '$_stage中…（引擎未报告百分比）',
                      style: TextStyle(color: _gray, fontSize: 12.5),
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.lg))),
                    onPressed: _cancelling
                        ? null
                        : () async {
                            // 只发取消信号，_running 等任务真正结束才复位，
                            // 避免重复开始撞 BUSY。
                            setState(() {
                              _cancelling = true;
                              _stage = '取消中';
                            });
                            await RealsrEngine.cancel();
                          },
                    child: Text(_cancelling ? '取消中…' : '取消超分'),
                  ),
                ] else
                  FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: _blue,
                        minimumSize: const Size.fromHeight(46),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.lg))),
                    onPressed: _supported == null ||
                            (_inW > 0 && !checkUpscaleSize(_inW, _inH, _scale).ok)
                        ? null
                        : _run,
                    child: Text(_supported == null ? '检测设备中…' : '开始超分 x$_scale'),
                  ),
              ],
            ]),
      ),
    );
  }

  Widget _chip(String label, bool active, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: active ? _blue.withOpacity(0.12) : _card,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: active
              ? Border.all(color: _blue.withOpacity(0.45), width: 1)
              : Border.all(color: Colors.transparent, width: 1),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: onTap == null
                ? _gray.withOpacity(0.5)
                : active
                    ? _blueDark
                    : _ink,
          ),
        ),
      ),
    );
  }
}

/// 打开超分面板的便捷方法。
void showUpscaleSheet(
  BuildContext context, {
  required String inputPath,
  required String outputPath,
  required void Function(
          UpscaleResult result, UpscaleModel model, int scale, bool stripped)
      onDone,
}) {
  showFrostedPanel(
    context,
    dragToClose: true,
    builder: (context) => UpscaleSheet(
      inputPath: inputPath,
      outputPath: outputPath,
      onDone: onDone,
    ),
  );
}
