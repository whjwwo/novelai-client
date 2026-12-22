import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'theme.dart';

/// 客户端日志：环形保留最近 2000 条 / 7 天，持久化到本地文件。
/// 绝不记录 Token 原文：写入前对长串做掩码，只留尾 4 位。
class LogEntry {
  final DateTime time;
  final String level; // INFO / WARN / ERROR
  final String tag;
  final String message;
  const LogEntry(this.time, this.level, this.tag, this.message);

  String get line =>
      '${time.toIso8601String().substring(0, 19).replaceAll('T', ' ')} '
      '[$level] [$tag] $message';
}

class AppLog {
  AppLog._();
  static final AppLog instance = AppLog._();

  static const int _maxEntries = 2000;
  final List<LogEntry> _entries = [];
  File? _file;
  bool _ready = false;
  final List<String> _pendingLines = [];
  Timer? _flushTimer;

  List<LogEntry> get entries => List.unmodifiable(_entries);

  static String maskSecrets(String s) {
    // NovelAI Persistent Token 及任何长密钥串：只留尾 4 位
    return s.replaceAllMapped(
      RegExp(r'[A-Za-z0-9_\-]{24,}'),
      (m) {
        final v = m.group(0)!;
        return '••••${v.substring(v.length - 4)}';
      },
    );
  }

  Future<void> init() async {
    if (_ready) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      _file = File('${dir.path}/app.log');
      if (await _file!.exists()) {
        final lines = await _file!.readAsLines();
        final cutoff = DateTime.now().subtract(const Duration(days: 7));
        for (final line in lines) {
          final e = _parse(line);
          if (e != null && e.time.isAfter(cutoff)) _entries.add(e);
        }
        _trim();
      }
    } catch (_) {}
    _ready = true;
  }

  LogEntry? _parse(String line) {
    final m = RegExp(r'^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) '
            r'\[(INFO|WARN|ERROR)\] \[([^\]]+)\] (.*)$')
        .firstMatch(line);
    if (m == null) return null;
    final t = DateTime.tryParse(m.group(1)!.replaceAll(' ', 'T'));
    if (t == null) return null;
    return LogEntry(t, m.group(2)!, m.group(3)!, m.group(4)!);
  }

  void _trim() {
    if (_entries.length > _maxEntries) {
      _entries.removeRange(0, _entries.length - _maxEntries);
    }
  }

  void log(String tag, String message, {String level = 'INFO'}) {
    final entry =
        LogEntry(DateTime.now(), level, tag, maskSecrets(message));
    _entries.add(entry);
    _trim();
    if (_file != null) {
      // 批量落盘：800ms 合并追加，生成流式帧等高频日志不逐条写文件
      _pendingLines.add(entry.line);
      _flushTimer ??= Timer(const Duration(milliseconds: 800), _flush);
    }
  }

  void _flush() {
    _flushTimer = null;
    final f = _file;
    if (f == null || _pendingLines.isEmpty) return;
    final text = '${_pendingLines.join('\n')}\n';
    _pendingLines.clear();
    if (_entries.length >= _maxEntries) {
      f.writeAsString(exportText()).catchError((_) => f);
    } else {
      f.writeAsString(text, mode: FileMode.append).catchError((_) => f);
    }
  }

  void info(String tag, String message) => log(tag, message);
  void warn(String tag, String message) => log(tag, message, level: 'WARN');
  void error(String tag, String message) =>
      log(tag, message, level: 'ERROR');

  String exportText() =>
      '${_entries.map((e) => e.line).join('\n')}\n';

  Future<void> clear() async {
    _entries.clear();
    try {
      await _file?.writeAsString('');
    } catch (_) {}
  }

  Future<File> exportFile() async {
    final dir = await getTemporaryDirectory();
    final stamp = DateTime.now()
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(RegExp(r'[:T]'), '-');
    final f = File('${dir.path}/novelai-client-log-$stamp.txt');
    await f.writeAsString(
        '水苍玉日志导出 $stamp\n'
        '（不含 Token 原文，仅尾 4 位掩码）\n'
        '----------------------------------------\n'
        '${exportText()}');
    return f;
  }
}

/// 日志查看页：浅色苹果风，可筛选错误、复制、导出分享、清空。
class LogPage extends StatefulWidget {
  const LogPage({super.key});
  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  bool _errorsOnly = false;

  Color _levelColor(String level) {
    switch (level) {
      case 'ERROR':
        return AppColors.red;
      case 'WARN':
        return AppColors.orange;
      default:
        return AppColors.ink2;
    }
  }

  Future<void> _export() async {
    try {
      final f = await AppLog.instance.exportFile();
      await SharePlus.instance.share(ShareParams(
        files: [XFile(f.path)],
        subject: '水苍玉日志',
      ));
    } catch (e) {
      if (mounted) {
        showErrorToast(context, '导出失败：$e', next: '检查存储空间后重试');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = AppLog.instance.entries.reversed.toList();
    final list = _errorsOnly
        ? all.where((e) => e.level == 'ERROR' || e.level == 'WARN').toList()
        : all;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('日志',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: AppColors.ink,
        actions: [
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_outlined, size: 19),
            onPressed: () async {
              await Clipboard.setData(
                  ClipboardData(text: AppLog.instance.exportText()));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('日志已复制')));
              }
            },
          ),
          IconButton(
            tooltip: '导出文件',
            icon: const Icon(Icons.ios_share_outlined, size: 19),
            onPressed: _export,
          ),
          IconButton(
            tooltip: '清空',
            icon: const Icon(Icons.delete_outline, size: 19),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('清空日志？'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c, false),
                        child: const Text('取消')),
                    FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: AppColors.blue),
                        onPressed: () => Navigator.pop(c, true),
                        child: const Text('清空')),
                  ],
                ),
              );
              if (ok == true) {
                await AppLog.instance.clear();
                if (mounted) setState(() {});
              }
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Row(
              children: [
                _filterChip('全部 ${all.length}', !_errorsOnly,
                    () => setState(() => _errorsOnly = false)),
                const SizedBox(width: 8),
                _filterChip(
                    '错误/警告 ${all.where((e) => e.level != 'INFO').length}',
                    _errorsOnly,
                    () => setState(() => _errorsOnly = true)),
                const Spacer(),
                Text('不含 Token 原文',
                    style: TextStyle(fontSize: 12, color: AppColors.ink2)),
              ],
            ),
          ),
          Expanded(
            child: list.isEmpty
                ? const AppEmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: '暂无日志',
                    message: '生成或查询后，记录会出现在这里。',
                  )
                : ListView.separated(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    itemCount: list.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: AppColors.separator),
                    itemBuilder: (context, i) {
                      final e = list[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: _levelColor(e.level)
                                        .withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(AppRadius.xs),
                                  ),
                                  child: Text(e.level,
                                      style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: _levelColor(e.level))),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${e.time.month}/${e.time.day} '
                                  '${e.time.hour.toString().padLeft(2, '0')}:'
                                  '${e.time.minute.toString().padLeft(2, '0')}:'
                                  '${e.time.second.toString().padLeft(2, '0')}'
                                  ' · ${e.tag}',
                                  style: TextStyle(
                                      fontSize: 12, color: AppColors.ink2),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            SelectableText(e.message,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.4,
                                    color: AppColors.ink)),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppColors.blueTint : AppColors.cardSolid,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(
              color: selected
                  ? AppColors.blue.withOpacity(0.35)
                  : AppColors.line),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: selected ? AppColors.blueDeep : AppColors.ink2)),
      ),
    );
  }
}
