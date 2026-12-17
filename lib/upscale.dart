import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

const Color _blue = AppColors.blue;
const Color _blueDark = AppColors.blueDeep;
const Color _ink = AppColors.ink;
const Color _gray = AppColors.ink2;
const Color _card = AppColors.fillSolid;
class UpscaleModel {
  final String dirName; // assets/realsr 下的模型目录名
  final String label;
  final List<int> scales;
  const UpscaleModel(this.dirName, this.label, this.scales);
}

const List<UpscaleModel> kUpscaleModels = [
  UpscaleModel('models-Real-ESRGANv3-anime', 'v3-anime（推荐）', [2, 3, 4]),
  UpscaleModel('models-Real-ESRGAN-anime', 'anime', [4]),
  UpscaleModel('models-RealeSR-general-v3', 'general-v3', [4]),
];

class UpscaleResult {
  final String outputPath;
  final int width;
  final int height;
  final bool stripped;
  final String verifyReport;
  const UpscaleResult({
    required this.outputPath,
    required this.width,
    required this.height,
    required this.stripped,
    required this.verifyReport,
  });
}

/// RealSR 原生引擎通道封装。
/// 协议见 docs/realsr-native.md；二进制以 jniLibs lib*.so 形式从
/// nativeLibraryDir 执行，模型首次释放到 filesDir。
class RealsrEngine {
  static const MethodChannel _method =
      MethodChannel('novelai_client/realsr');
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
    return UpscaleResult(
      outputPath: res['outputPath'] as String? ?? outputPath,
      width: (res['width'] as num?)?.toInt() ?? 0,
      height: (res['height'] as num?)?.toInt() ?? 0,
      stripped: res['stripped'] == true,
      verifyReport: res['verifyReport'] as String? ?? '',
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
  final void Function(UpscaleResult result, UpscaleModel model, int scale,
      bool stripped) onDone;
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
  bool _running = false;
  bool? _supported;
  String _stage = '';
  double _percent = -1;
  int _inW = 0;
  int _inH = 0;
  StreamSubscription<Map<dynamic, dynamic>>? _sub;

  @override
  void initState() {
    super.initState();
    RealsrEngine.isSupported().then((v) {
      if (mounted) setState(() => _supported = v);
    });
    _readSize();
  }

  Future<void> _readSize() async {
    try {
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
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _stage = '准备';
      _percent = -1;
    });
    _sub = RealsrEngine.progressStream().listen((e) {
      if (!mounted) return;
      setState(() {
        _stage = e['stage'] as String? ?? _stage;
        _percent = (e['percent'] as num?)?.toDouble() ?? -1;
      });
    }, onError: (_) {});
    try {
      final result = await RealsrEngine.upscale(
        inputPath: widget.inputPath,
        outputPath: widget.outputPath,
        modelDirName: _model.dirName,
        scale: _scale,
        stripMetadata: _strip,
        deepAntiWatermark: _deep,
      );
      await _sub?.cancel();
      if (!mounted) return;
      Navigator.pop(context);
      widget.onDone(result, _model, _scale, _strip);
    } on PlatformException catch (e) {
      await _sub?.cancel();
      if (!mounted) return;
      setState(() => _running = false);
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('超分失败：${e.message ?? e.code}'), margin: const EdgeInsets.fromLTRB(16, 0, 16, 16), duration: const Duration(milliseconds: 1600)));
    } catch (e) {
      await _sub?.cancel();
      if (!mounted) return;
      setState(() => _running = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('超分失败：$e'), margin: const EdgeInsets.fromLTRB(16, 0, 16, 16), duration: const Duration(milliseconds: 1600)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final outW = _inW * _scale;
    final outH = _inH * _scale;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            const Text('超分放大',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(width: 8),
            const Text('RealSR 本地引擎',
                style: TextStyle(color: _gray, fontSize: 12.5)),
            const Spacer(),
            if (_inW > 0)
              Text('$_inW×$_inH → $outW×$outH',
                  style: const TextStyle(color: _blueDark, fontSize: 12.5)),
          ]),
          const SizedBox(height: 14),
          if (_supported == false)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _card,
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Text(
                '当前设备不支持本地超分（需要 arm64 设备）。',
                style: TextStyle(color: _gray, fontSize: 13.5),
              ),
            )
          else ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final m in kUpscaleModels)
                  _chip(m.label, m == _model, () {
                    setState(() {
                      _model = m;
                      if (!m.scales.contains(_scale)) {
                        _scale = m.scales.first;
                      }
                    });
                  }),
              ]),
            ),
            const SizedBox(height: 12),
            Row(children: [
              const Text('倍数',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 12),
              for (final s in [2, 3, 4])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _chip(
                    'x$s',
                    _scale == s,
                    _model.scales.contains(s)
                        ? () => setState(() => _scale = s)
                        : null,
                  ),
                ),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('擦除元数据', style: TextStyle(fontSize: 14)),
              subtitle: const Text('含 NovelAI Stealth 隐写；原图保留元数据',
                  style: TextStyle(fontSize: 12, color: _gray)),
              value: _strip,
              activeColor: _blue,
              onChanged:
                  _running ? null : (v) => setState(() => _strip = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('深度去水印', style: TextStyle(fontSize: 14)),
              subtitle: const Text('微裁剪重采样 + 感知抖动',
                  style: TextStyle(fontSize: 12, color: _gray)),
              value: _deep,
              activeColor: _blue,
              onChanged: _running || !_strip
                  ? null
                  : (v) => setState(() => _deep = v),
            ),
            const SizedBox(height: 10),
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
                      : '$_stage…',
                  style: const TextStyle(color: _gray, fontSize: 12.5),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48)),
                onPressed: () async {
                  await RealsrEngine.cancel();
                  if (mounted) setState(() => _running = false);
                },
                child: const Text('取消超分'),
              ),
            ] else
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: _blue,
                    minimumSize: const Size.fromHeight(48)),
                onPressed: _supported == null ? null : _run,
                child: Text('开始超分 x$_scale'),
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? _blue.withOpacity(0.14) : _card,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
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
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (context) => UpscaleSheet(
      inputPath: inputPath,
      outputPath: outputPath,
      onDone: onDone,
    ),
  );
}
