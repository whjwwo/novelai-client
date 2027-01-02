import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'log_mask.dart' as log_mask;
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

  /// 落盘行：消息内换行转义（审计 P1-12），重启重读时堆栈续行不丢。
  String get fileLine =>
      '${time.toIso8601String().substring(0, 19).replaceAll('T', ' ')} '
      '[$level] [$tag] ${AppLog.escapeMessage(message)}';
}

class AppLog {
  AppLog._();
  static final AppLog instance = AppLog._();

  /// 当前版本号，由 main 启动时注入（单源 kAppVersion，见 update_check.dart），
  /// 写进导出/复制的日志头，定位问题先看版本。未注入时显示「未知」。
  static String appVersion = '';

  static const int _maxEntries = 2000;
  final List<LogEntry> _entries = [];
  File? _file;
  bool _ready = false;
  final List<String> _pendingLines = [];
  Timer? _flushTimer;

  /// 落盘串行链（审计 P1-12）：append/整文件重写/clear 全部排同一条链，
  /// 不再并发交错；单步失败不拖死后续。
  Future<void> _writeChain = Future.value();

  Future<void> _enqueueWrite(Future<void> Function() op) {
    final run = _writeChain.then((_) => op());
    _writeChain = run.then((_) {}, onError: (_) {});
    return run;
  }

  List<LogEntry> get entries => List.unmodifiable(_entries);

  /// 结构化脱敏（审计 P1-2）：实现抽到 log_mask.dart 纯逻辑，
  /// Bearer/键值/userinfo/sk-/JWT/长串全覆盖，只留尾 4 位。
  static String maskSecrets(String s) => log_mask.maskSecrets(s);

  /// 落盘转义：反斜杠先行，再换行/回车，单行可逆。
  static String escapeMessage(String s) => s
      .replaceAll('\\', '\\\\')
      .replaceAll('\n', '\\n')
      .replaceAll('\r', '\\r');

  static String unescapeMessage(String s) {
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (s[i] == '\\' && i + 1 < s.length) {
        final n = s[i + 1];
        if (n == 'n') { buf.write('\n'); i++; continue; }
        if (n == 'r') { buf.write('\r'); i++; continue; }
        if (n == '\\') { buf.write('\\'); i++; continue; }
      }
      buf.write(s[i]);
    }
    return buf.toString();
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
          final e = parseLine(line);
          if (e != null && e.time.isAfter(cutoff)) _entries.add(e);
        }
        _trim();
      }
    } catch (_) {}
    _ready = true;
  }

  /// 解析一行落盘日志（单测入口）；格式不符返回 null。
  static LogEntry? parseLine(String line) {
    final m = RegExp(r'^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) '
            r'\[(INFO|WARN|ERROR)\] \[([^\]]+)\] (.*)$')
        .firstMatch(line);
    if (m == null) return null;
    final t = DateTime.tryParse(m.group(1)!.replaceAll(' ', 'T'));
    if (t == null) return null;
    return LogEntry(t, m.group(2)!, m.group(3)!, unescapeMessage(m.group(4)!));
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
      _pendingLines.add(entry.fileLine);
      _flushTimer ??= Timer(const Duration(milliseconds: 800), _flush);
    }
  }

  void _flush() {
    _flushTimer = null;
    final f = _file;
    if (f == null || _pendingLines.isEmpty) return;
    final pending = List<String>.of(_pendingLines);
    _pendingLines.clear();
    // 达上限时整文件重写（只写条目行，不带导出头）；快照在入队时取，
    // 与 clear 的先后由串行链保证，不会复活已清日志。
    final rewrite = _entries.length >= _maxEntries
        ? '${_entries.map((e) => e.fileLine).join('\n')}\n'
        : null;
    _enqueueWrite(() async {
      try {
        if (rewrite != null) {
          await f.writeAsString(rewrite);
        } else {
          await f.writeAsString('${pending.join('\n')}\n',
              mode: FileMode.append);
        }
      } catch (_) {}
    });
  }

  void info(String tag, String message) => log(tag, message);
  void warn(String tag, String message) => log(tag, message, level: 'WARN');
  void error(String tag, String message) =>
      log(tag, message, level: 'ERROR');

  /// 操作面包屑：关键动作（生成/重试/取消/复制等）留一条 [操作] 日志，
  /// 随日志落盘、重启后仍在；导出时在头部汇总最近 30 条，
  /// 看日志先知道用户刚才做了什么。绝不记提示词/Token 原文。
  void breadcrumb(String action) => log('操作', action);

  /// 最近操作面包屑（时间正序，最多 30 条）。
  List<LogEntry> get breadcrumbs {
    final ops = _entries.where((e) => e.tag == '操作').toList();
    return ops.length <= 30 ? ops : ops.sublist(ops.length - 30);
  }

  String get _header {
    final crumbs = breadcrumbs;
    final buf = StringBuffer()
      ..writeln(
          '水苍玉 v${appVersion.isEmpty ? '未知' : appVersion} 日志导出 ${DateTime.now().toIso8601String().substring(0, 19).replaceAll('T', ' ')}')
      ..writeln('（不含 Token 原文，仅尾 4 位掩码）')
      ..writeln('最近操作（面包屑 ${crumbs.length} 条）：');
    if (crumbs.isEmpty) {
      buf.writeln('  （暂无）');
    } else {
      for (final e in crumbs) {
        buf.writeln(
            '  ${e.time.hour.toString().padLeft(2, '0')}:${e.time.minute.toString().padLeft(2, '0')}:${e.time.second.toString().padLeft(2, '0')} ${e.message}');
      }
    }
    buf.writeln('----------------------------------------');
    return buf.toString();
  }

  String exportText() => '$_header${_entries.map((e) => e.line).join('\n')}\n';

  Future<void> clear() async {
    // 同步清 pending + 定时器（审计 P1-12）：清空后旧日志不再复活；
    // 截断排进串行链，已入队的旧写入先完成再被截断覆盖。
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingLines.clear();
    _entries.clear();
    final f = _file;
    if (f != null) {
      await _enqueueWrite(() async {
        try {
          await f.writeAsString('');
        } catch (_) {}
      });
    }
  }

  Future<File> exportFile() async {
    final dir = await getTemporaryDirectory();
    final stamp = DateTime.now()
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(RegExp(r'[:T]'), '-');
    final f = File('${dir.path}/novelai-client-log-$stamp.txt');
    // exportText 头部已含版本号 + 最近操作面包屑，不再重复加头
    await f.writeAsString(exportText());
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
    HapticFeedback.selectionClick();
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
              HapticFeedback.selectionClick();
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
              HapticFeedback.selectionClick();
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
                Text(
                    'v${AppLog.appVersion.isEmpty ? '未知' : AppLog.appVersion} · 不含 Token 原文',
                    style: TextStyle(fontSize: 12, color: AppColors.ink2)),
              ],
            ),
          ),
          // 最近操作面包屑：导出日志头部同款汇总，页内先看用户刚做了什么
          if (AppLog.instance.breadcrumbs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '最近操作：${AppLog.instance.breadcrumbs.reversed.take(4).map((e) => e.message).join(' › ')}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, height: 1.45, color: AppColors.ink2),
                ),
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
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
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
