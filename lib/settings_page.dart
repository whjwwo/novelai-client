part of 'main.dart';

// 由 main.dart 机械拆分（P1 降回归风险），与主页共享私有符号。

class SettingsPage extends StatefulWidget {
  final VoidCallback onAccountsChanged;
  final VoidCallback onSettingsChanged;

  /// 「去灵感图库管理」直达（beta.9 P1-11）：主页关设置面板后打开图库。
  final VoidCallback? onOpenExplore;
  const SettingsPage({
    super.key,
    required this.onAccountsChanged,
    required this.onSettingsChanged,
    this.onOpenExplore,
  });
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with WidgetsBindingObserver {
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
  // 超分可选模型管理（P1-5）：占用/已下载状态，init 时读磁盘
  final _srBytes = <String, int>{};
  final _srDownloaded = <String, bool>{};
  String? _srBusyDir;
  double? _srProgress;
  final _searchCtrl = TextEditingController();
  String _query = '';
  final _scrollCtrl = ScrollController();
  bool _showTop = false;

  /// 权限详情展开态：null=自动（有未启用项展开、全启用收起，P1-9）。
  bool? _permExpanded;

  /// API 风险长文展开（官方时默认收起一行，P1-14）。
  bool _showApiRisk = false;

  /// 本轮 build 搜索命中的行数（build 先建分组再建头部，故可显示「N 项」）。
  int _matchCount = 0;
  final _sectionKeys = <String, GlobalKey>{};
  GlobalKey _keyFor(String title) =>
      _sectionKeys.putIfAbsent(title, () => GlobalKey());

  /// 分组兜底关键词：行文本搜不到的常用词（代理等）仍能定位到分组。
  /// 行级索引本身自动取自每行控件的标题/说明文字，不再手维护（P0-4）。
  static const _sectionKeywords = <String, String>{
    'NovelAI 账号': '账号 token 登录 添加 切换 anlas 额度',
    'API 站点': 'api 站点 官方 第三方 自定义 地址 url 代理',
    '外观与显示': '主题 深色 浅色 外观 额度 圆点 氛围 看板娘 刷新率 显示',
    '生成行为': '取消 收起 悬浮 流式 尺寸 步数 生成',
    '后台生成': '后台 通知 权限 电池 白名单 自启动 保活 锁屏 相册',
    '保存与导出': '保存 导出 格式 png jpg webp 质量 相册',
    '超分模型': '超分 模型 下载 删除 占用 存储 空间 realesrgan x4plus nomosuni illustrationjanai',
    '智能补全': '补全 词库 字典 法典 拼音 译名 热度 danbooru amenorira ecdict 下载',
    '灵感图库': '灵感 图库 来源 分级 排序 审查 马赛克 复制 包含 画师 版权 元数据 danbooru gelbooru 账户',
    '日志': '日志 导出 错误 记录 log',
    '版本更新': '更新 版本 预览版 正式版 检查 github 下载 安装',
    '关于': '关于 版本 仓库 致谢 水苍玉 看板娘',
  };

  /// 搜索同义词：口语词映射到行文本里的词。
  static const _synonyms = <String, List<String>>{
    '主题': ['外观主题'],
    '暗色': ['深色'],
    '夜间': ['深色'],
    '相册': ['相册权限', '权限状态'],
    '通知': ['通知权限', '完成通知', '权限状态'],
    '额度': ['v5 额度', 'anlas'],
    '词库': ['词库管理', '对照表', '标签库', '拼音数据', '词典', '法典'],
    '下载': ['词库管理', '检查更新', '超分模型'],
  };

  /// 顶部目录（P0-3/4）：快捷胶囊改为真分组导航，点按滚动定位。
  static const _directory = <(String, String)>[
    ('账号', 'NovelAI 账号'),
    ('站点', 'API 站点'),
    ('外观', '外观与显示'),
    ('生成', '生成行为'),
    ('后台', '后台生成'),
    ('导出', '保存与导出'),
    ('超分', '超分模型'),
    ('补全', '智能补全'),
    ('灵感', '灵感图库'),
    ('日志', '日志'),
    ('更新', '版本更新'),
    ('关于', '关于'),
  ];

  bool get _searching => _query.trim().isNotEmpty;

  bool _isDivider(Widget w) => w is Padding && w.child is Divider;

  /// 自动行级索引：递归收集一行控件里的可见文字（标题/说明/按钮/分段标签）。
  String _widgetText(Widget w, [int depth = 0]) {
    if (depth > 8) return '';
    final buf = StringBuffer();
    void add(Widget? c) {
      if (c != null) buf.write(' ${_widgetText(c, depth + 1)}');
    }

    if (w is Text) {
      buf.write(w.data ?? w.textSpan?.toPlainText() ?? '');
    } else if (w is SettingSwitchRow) {
      buf.write('${w.title} ${w.subtitle ?? ''}');
    } else if (w is ListTile) {
      add(w.title);
      add(w.subtitle);
    } else if (w is DragSegmented) {
      buf.write(w.items.map((e) => e.$2).join(' '));
    } else if (w is ChoiceChip) {
      add(w.label);
    } else if (w is FilledButton) {
      add(w.child);
    } else if (w is OutlinedButton) {
      add(w.child);
    } else if (w is TextButton) {
      add(w.child);
    } else if (w is TextField) {
      buf.write(
          '${w.decoration?.labelText ?? ''} ${w.decoration?.hintText ?? ''}');
    } else if (w is AccountSwitcher) {
      buf.write('添加账号 当前 删除账号 ${w.accounts.map((a) => a.name).join(' ')}');
    } else if (w is MascotAboutCard) {
      buf.write('水苍玉 看板娘 苍青 米白 雾白 深水青 发色');
    } else if (w is Flex) {
      for (final c in w.children) {
        add(c);
      }
    } else if (w is Wrap) {
      for (final c in w.children) {
        add(c);
      }
    } else if (w is Padding) {
      add(w.child);
    } else if (w is Container) {
      add(w.child);
    } else if (w is Expanded) {
      add(w.child);
    } else if (w is Flexible) {
      add(w.child);
    } else if (w is Align) {
      add(w.child);
    } else if (w is Center) {
      add(w.child);
    } else if (w is SizedBox) {
      add(w.child);
    } else if (w is InkWell) {
      add(w.child);
    } else if (w is Material) {
      add(w.child);
    } else if (w is GestureDetector) {
      add(w.child);
    } else if (w is Opacity) {
      add(w.child);
    } else if (w is IgnorePointer) {
      add(w.child);
    } else if (w is ClipRRect) {
      add(w.child);
    } else if (w is Pressable) {
      buf.write(w.semanticLabel ?? '');
      add(w.child);
    } else if (w is IconButton) {
      buf.write(w.tooltip ?? '');
    } else if (w is PopupMenuButton) {
      buf.write(w.tooltip ?? '');
    }
    return buf.toString();
  }

  bool _rowMatches(Widget w, String q) {
    final text = _widgetText(w).toLowerCase();
    if (text.contains(q)) return true;
    for (final term in _synonyms[q] ?? const <String>[]) {
      if (text.contains(term)) return true;
    }
    return false;
  }

  bool _isCollapsed(String title) =>
      _settings.settingsCollapsed.contains(title);

  void _toggleCollapsed(String title) {
    final list = _settings.settingsCollapsed;
    setState(() {
      if (list.contains(title)) {
        list.remove(title);
      } else {
        list.add(title);
      }
    });
    SettingsStore.instance.save();
  }

  void _jumpTo(String title) {
    if (_isCollapsed(title)) _toggleCollapsed(title);
    void ensure() {
      final ctx = _keyFor(title).currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutCubic,
            alignment: 0.02);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_keyFor(title).currentContext != null) {
        ensure();
      } else if (_scrollCtrl.hasClients) {
        // 目标分组还没构建（长列表懒构建）：先滚到底触发构建再定位
        _scrollCtrl
            .animateTo(_scrollCtrl.position.maxScrollExtent,
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOut)
            .then((_) =>
                WidgetsBinding.instance.addPostFrameCallback((_) => ensure()));
      }
    });
  }

  AppSettings get _settings => SettingsStore.instance.settings;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollCtrl.addListener(() {
      final show = _scrollCtrl.hasClients && _scrollCtrl.offset > 700;
      if (show != _showTop && mounted) setState(() => _showTop = show);
    });
    _loadBooruAccounts();
    _loadBgPerm();
    _loadSrModels();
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

  bool get _permHasProblem =>
      _bgPerm != null &&
      (!_bgPerm!.notifications ||
          !_bgPerm!.media ||
          !_bgPerm!.batteryWhitelist);

  String get _permSummary {
    final p = _bgPerm;
    if (p == null) return '读取中…';
    String st(bool v) => v ? '已启用' : '未启用';
    return '通知 ${st(p.notifications)} · 相册 ${st(p.media)} · 电池 ${st(p.batteryWhitelist)}';
  }

  /// 后台保护权限行：状态徽章（已启用蓝/未启用橙）+ 点按跳转启用。
  /// [neutralAction]=系统无法检测的项（自启动）：徽章「去设置」中性文案，
  /// 不装检测状态（beta.9 P0-2）；enabled=null 且可检测=真读取中（中性灰）。
  Widget _bgPermRow({
    required String title,
    required String subtitle,
    required bool? enabled,
    required VoidCallback onTap,
    bool neutralAction = false,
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
                      style: TextStyle(
                          fontSize: 15, letterSpacing: -0.15, color: kInk)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style:
                          TextStyle(fontSize: 12, height: 1.35, color: kGray)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: enabled == true && !neutralAction
                    ? kBlue.withOpacity(0.10)
                    : enabled == false && !neutralAction
                        ? AppColors.orange.withOpacity(0.12)
                        : AppColors.fillSolid,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text(
                neutralAction
                    ? '去设置'
                    : enabled == null
                        ? '读取中'
                        : (enabled ? '已启用' : '未启用'),
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: neutralAction || enabled == null
                        ? kGray
                        : enabled
                            ? kBlue
                            : AppColors.warnText),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 18, color: kGray),
          ]),
        ),
      ),
    );
  }

  String _fmtBytes(int bytes) => bytes >= 1048576
      ? '${(bytes / 1048576).toStringAsFixed(bytes >= 10485760 ? 0 : 1)} MB'
      : '${(bytes / 1024).toStringAsFixed(0)} KB';

  Future<void> _loadSrModels() async {
    for (final m in kUpscaleModels.where((m) => m.downloadable)) {
      final bytes = await UpscaleModelStore.diskBytes(m);
      final ok = await UpscaleModelStore.isDownloaded(m, m.scales.first);
      if (!mounted) return;
      setState(() {
        _srBytes[m.dirName] = bytes;
        _srDownloaded[m.dirName] = ok;
      });
    }
  }

  /// 下载/重新下载可选超分模型：复用 UpscaleModelStore 下载逻辑；
  /// 重新下载先删旧文件（ensureDownloaded 见已下载会直接返回）。
  Future<void> _downloadSrModel(UpscaleModel m,
      {bool redownload = false}) async {
    if (_srBusyDir != null) return;
    setState(() {
      _srBusyDir = m.dirName;
      _srProgress = 0;
    });
    try {
      if (redownload) await UpscaleModelStore.deleteModel(m);
      await UpscaleModelStore.ensureDownloaded(m, m.scales.first,
          onProgress: (v) {
        if (mounted) setState(() => _srProgress = v);
      });
      if (mounted) _snack('${m.label} 已下载');
    } catch (e) {
      if (mounted) _snackError('模型下载失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _srBusyDir = null;
          _srProgress = null;
        });
      }
      await _loadSrModels();
    }
  }

  Future<void> _deleteSrModel(UpscaleModel m) async {
    if (_srBusyDir != null) return;
    final selected = _settings.upscaleModel == m.dirName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 ${m.label}？'),
        content: Text('将释放 ${_fmtBytes(_srBytes[m.dirName] ?? 0)}。'
            '${selected ? '这是当前选中的超分模型，删除后下次超分会自动重新下载。' : '需要时可随时重新下载。'}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await UpscaleModelStore.deleteModel(m);
      if (mounted) _snack('已删除 ${m.label}');
    } catch (e) {
      if (mounted) _snackError('删除失败：$e');
    }
    await _loadSrModels();
  }

  /// 超分可选模型行：名称/说明/占用 + 下载、重新下载、删除入口。
  Widget _srModelRow(UpscaleModel m) {
    final downloaded = _srDownloaded[m.dirName] ?? false;
    final bytes = _srBytes[m.dirName] ?? 0;
    final busy = _srBusyDir == m.dirName;
    final anyBusy = _srBusyDir != null;
    return _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Text(m.label, style: const TextStyle(fontSize: 15)),
        ),
        Text(
          busy
              ? '下载中 ${((_srProgress ?? 0) * 100).round()}%'
              : downloaded
                  ? '已下载 · 占用 ${_fmtBytes(bytes)}'
                  : bytes > 0
                      ? '未下完整 · 占用 ${_fmtBytes(bytes)}'
                      : '未下载 · ${m.downloadSizeLabel}',
          style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: downloaded ? kBlue : kGray),
        ),
      ]),
      const SizedBox(height: 3),
      Text(m.desc, style: TextStyle(fontSize: 12.5, color: kGray)),
      if (busy) ...[
        const SizedBox(height: 8),
        LinearProgressIndicator(
            value: (_srProgress ?? 0) > 0 ? _srProgress : null,
            color: kBlue,
            backgroundColor: AppColors.fillSolid),
      ],
      const SizedBox(height: 4),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        if (!downloaded)
          TextButton.icon(
            onPressed: anyBusy ? null : () => _downloadSrModel(m),
            icon: const Icon(Icons.download_outlined, size: 17),
            label: Text(bytes > 0 ? '继续下载' : '下载'),
          )
        else ...[
          TextButton.icon(
            onPressed:
                anyBusy ? null : () => _downloadSrModel(m, redownload: true),
            icon: const Icon(Icons.refresh, size: 17),
            label: const Text('重新下载'),
          ),
          TextButton.icon(
            onPressed: anyBusy ? null : () => _deleteSrModel(m),
            icon: Icon(Icons.delete_outline, size: 17, color: AppColors.red),
            label: Text('删除', style: TextStyle(color: AppColors.red)),
          ),
        ],
        if (!downloaded && bytes > 0)
          TextButton.icon(
            onPressed: anyBusy ? null : () => _deleteSrModel(m),
            icon: Icon(Icons.delete_outline, size: 17, color: AppColors.red),
            label: Text('删除残留', style: TextStyle(color: AppColors.red)),
          ),
      ]),
    ]));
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
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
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
    // 审计 P1-1：只 https；http 仅 localhost/局域网且二次确认明文风险；
    // 保存清洗值（剥 userinfo/query），原文不落盘。
    final check = checkBaseUrl(_customApiBaseC.text);
    if (!check.ok) {
      _snack(check.error == 'empty'
          ? 'Base URL 无效，请填 https:// 开头的完整地址'
          : check.error!);
      return;
    }
    if (check.needsInsecureConfirm) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('使用 http 明文地址？'),
          content: Text('「${check.host}」是局域网/本机地址。http 不加密，'
              '你的 Token 与提示词会在局域网内明文传输，同一网络下的人可能截获。'
              '只在你自己的可信网络里用。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            FilledButton(
                style: FilledButton.styleFrom(backgroundColor: kBlue),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('我已知晓，保存')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    _settings.customApiBase = check.sanitized!;
    _customApiBaseC.text = check.sanitized!;
    await _saveSettings();
    if (!mounted) return;
    setState(() {});
    widget.onAccountsChanged();
    _snack('自定义 API 地址已保存');
  }

  void _snack(String msg) {
    showTopToast(context, msg);
  }

  void _snackError(String msg) {
    showErrorToast(context, msg);
  }

  Future<void> _manualCheckUpdate() async {
    showTopToast(context, '正在检查更新…');
    final result =
        await UpdateChecker.checkDetailed(preview: _settings.previewUpdate);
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
              onPressed: () => Navigator.pop(context), child: const Text('稍后')),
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
        showErrorToast(context, '调起安装失败', next: '可到 GitHub Release 手动下载');
      }
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      showErrorToast(context, '下载失败：$e', next: '检查网络后重试');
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
        _snackError('Token 不能为空，粘贴官网生成的 Persistent API Token 再添加');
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
          fillColor: AppColors.fillSolid,
          isDense: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  Widget _section(String title,
      {required List<Widget> children,
      EdgeInsetsGeometry innerPadding = EdgeInsets.zero}) {
    final q = _query.trim().toLowerCase();
    var rows = children;
    if (q.isNotEmpty) {
      // 行级搜索（P0-4）：只留命中行并高亮，其余行折叠；搜分组全名显整组；
      // 行文本无命中但兜底关键词命中（如「代理」）显整组。
      final nonDivider = children.where((w) => !_isDivider(w)).toList();
      final matched = nonDivider.where((w) => _rowMatches(w, q)).toList();
      final whole = title.toLowerCase() == q ||
          (matched.isEmpty && (_sectionKeywords[title] ?? '').contains(q));
      if (!whole && matched.isEmpty) return const SizedBox.shrink();
      final shown = whole ? nonDivider : matched;
      _matchCount += shown.length;
      rows = [
        for (var i = 0; i < shown.length; i++) ...[
          if (i > 0) settingDivider,
          if (whole)
            shown[i]
          else
            Container(color: AppColors.blueTint, child: shown[i]),
        ],
      ];
    }
    final collapsed = q.isEmpty && _isCollapsed(title);
    return Column(
        key: _keyFor(title),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: q.isEmpty ? () => _toggleCollapsed(title) : null,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 22, 4, 7),
              child: Row(children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: AppColors.ink2)),
                const Spacer(),
                if (collapsed)
                  Text('已折叠', style: TextStyle(fontSize: 11.5, color: kGray)),
                Icon(collapsed ? Icons.chevron_right : Icons.expand_more,
                    size: 16, color: kGray),
              ]),
            ),
          ),
          if (!collapsed)
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                // P0-1 实底：白卡（深色深灰蓝卡）+ 描边，不再半透明叠透
                color: AppColors.cardSolid,
                borderRadius: BorderRadius.circular(AppRadius.xl),
                border: Border.all(color: AppColors.line),
              ),
              child: Padding(
                padding: innerPadding,
                child: Column(children: rows),
              ),
            ),
        ]);
  }

  /// 依赖禁用包裹（P1-8）：父开关关时子控件置灰不可调。
  Widget _dimmed(bool disabled, Widget child) => Opacity(
        opacity: disabled ? 0.42 : 1,
        child: IgnorePointer(ignoring: disabled, child: child),
      );

  /// 滑杆两端小字（P1-13）。
  Widget _sliderEnds(String left, String right) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(children: [
          Text(left, style: TextStyle(fontSize: 11, color: kGray)),
          const Spacer(),
          Text(right, style: TextStyle(fontSize: 11, color: kGray)),
        ]),
      );

  /// 词库按钮层级（P1-7）：已下载时「检查更新」为主钮、重新下载收进 ⋯；
  /// 未下载时下载为主钮。两钮等高、文字不折行。
  Widget _dictButtons({
    required bool downloaded,
    required bool busy,
    required String downloadLabel,
    required VoidCallback onDownload,
    required VoidCallback onCheck,
  }) {
    if (downloaded) {
      return Row(children: [
        Expanded(
          child: SizedBox(
            height: 40,
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kBlue),
              onPressed: busy ? null : onCheck,
              child: const Text('检查更新', maxLines: 1),
            ),
          ),
        ),
        const SizedBox(width: 6),
        PopupMenuButton<String>(
          tooltip: '更多',
          icon: Icon(Icons.more_horiz, size: 20, color: kGray),
          color: AppColors.cardSolid,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md)),
          onSelected: (v) {
            if (v == 'redownload' && !busy) onDownload();
          },
          itemBuilder: (_) => const [
            PopupMenuItem<String>(value: 'redownload', child: Text('重新下载')),
          ],
        ),
      ]);
    }
    return Row(children: [
      Expanded(
        child: SizedBox(
          height: 40,
          child: FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBlue),
            onPressed: busy ? null : onDownload,
            child: Text(downloadLabel, maxLines: 1),
          ),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: SizedBox(
          height: 40,
          child: OutlinedButton(
            onPressed: busy ? null : onCheck,
            child: const Text('检查更新', maxLines: 1),
          ),
        ),
      ),
    ]);
  }

  Widget _pad(Widget child) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 12), child: child);

  @override
  Widget build(BuildContext context) {
    final accounts = AccountManager.instance.accounts;
    // 先构建分组拿到搜索命中行数，头部才能显示「找到 N 项」（P0-4）
    _matchCount = 0;
    final sections = <Widget>[
      _section('NovelAI 账号',
          innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          children: [
            if (accounts.isEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: Text('尚未添加账号，在 NovelAI 官网生成 Persistent API Token 后添加。',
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
            if (accounts.isEmpty) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: kBlue),
                  onPressed: _addAccount,
                  child: const Text('添加账号'),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Text('Token 只保存在本机安全存储，界面掩码显示，不会上传第三方，也不会写进源码。长按账号胶囊拖动可切换。',
                style: TextStyle(fontSize: 12, color: kGray)),
          ]),
      _section('API 站点', children: [
        _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('请求发送到', style: TextStyle(fontSize: 15)),
          const SizedBox(height: 4),
          Text(
              '当前：${ApiSite.label}'
              '${_settings.apiSite == 'official' ? '' : '（第三方，非 NovelAI 官方）'}',
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: kInk)),
          Text(ApiSite.base,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: kGray)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final site in const [
              ('official', 'NovelAI 官方'),
              ('pkppkq', 'pkppkq'),
              ('pkppkq-direct', 'pkppkq 直连'),
              ('custom', '自定义'),
            ])
              ChoiceChip(
                label: Text(site.$2),
                selected: _settings.apiSite == site.$1,
                selectedColor: kBlue.withOpacity(0.10),
                backgroundColor: AppColors.cardSolid,
                side: BorderSide(
                    color: _settings.apiSite == site.$1
                        ? kBlue.withOpacity(0.30)
                        : AppColors.line),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill)),
                labelStyle: TextStyle(
                    fontSize: 12.5,
                    fontWeight: _settings.apiSite == site.$1
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: _settings.apiSite == site.$1 ? kBlue : kGray),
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
          if (_settings.apiSite != 'official' || _showApiRisk)
            Text(
                '风险提示：选择第三方站点后，你的 Token 与提示词会发送给该站点运营方，对方理论上可留存或滥用；额度查询等官方接口第三方可能不支持（生成不受影响）。默认官方，仅在你主动选择时启用，账号安全风险自担。',
                style: TextStyle(fontSize: 12, height: 1.45, color: kGray))
          else
            InkWell(
              onTap: () => setState(() => _showApiRisk = true),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text('默认官方；切第三方前会有风险确认 · 了解风险 ›',
                    style: TextStyle(fontSize: 12, color: kGray)),
              ),
            ),
        ])),
      ]),
      _section('外观与显示', children: [
        _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('外观主题', style: TextStyle(fontSize: 15)),
          const SizedBox(height: 10),
          DragSegmented<int>(
            items: const [(0, '跟随系统'), (1, '浅色'), (2, '深色')],
            selected: _settings.themeMode,
            onChanged: (m) {
              _settings.themeMode = m;
              themeModeNotifier.value = m;
              _saveSettings();
            },
          ),
        ])),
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
          Text(_settings.showDots ? '圆点窗口随当前图滑动，当前胶囊居中' : '历史圆点已关闭，开启后可调数量',
              style: TextStyle(fontSize: 12.5, color: kGray)),
          const SizedBox(height: 10),
          _dimmed(
            !_settings.showDots,
            DragSegmented<int>(
              items: const [(3, '3'), (5, '5'), (7, '7'), (9, '9')],
              selected: _settings.dotsWindow,
              onChanged: (v) {
                _settings.dotsWindow = v;
                _saveSettings();
                setState(() {});
              },
            ),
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
      ]),
      _section('生成行为', children: [
        _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
        _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
                          child: Text(size.$3, textAlign: TextAlign.center)),
                      selected: _settings.defaultWidth == size.$1 &&
                          _settings.defaultHeight == size.$2,
                      selectedColor: kBlue.withOpacity(0.10),
                      backgroundColor: AppColors.cardSolid,
                      side: BorderSide(
                          color: _settings.defaultWidth == size.$1 &&
                                  _settings.defaultHeight == size.$2
                              ? kBlue.withOpacity(0.30)
                              : AppColors.line),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.pill)),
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
                style: TextStyle(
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
          _sliderEnds('10 · 快', '40 · 精细'),
          const SizedBox(height: 4),
          Text('步数越多越慢、细节越稳；额度内免费上限以官方为准，下次生成生效',
              style: TextStyle(fontSize: 12, color: kGray)),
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
              final ok = await BackgroundGen.requestNotificationPermission();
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
          subtitle: _settings.backgroundGenerate
              ? '后台生成完成或失败时发手机通知（带缩略图）；在应用内时不弹'
              : '后台生成保护已关闭，开启后完成通知才生效',
          value: _settings.notifyOnComplete,
          onChanged: _settings.backgroundGenerate
              ? (v) {
                  _settings.notifyOnComplete = v;
                  _saveSettings();
                }
              : null,
        ),
        settingDivider,
        // 权限合并一行摘要（P1-9）：全启用时收起，点按展开详情
        InkWell(
          onTap: () => setState(
              () => _permExpanded = !(_permExpanded ?? _permHasProblem)),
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
                      const Text('权限状态',
                          style: TextStyle(fontSize: 15, letterSpacing: -0.15)),
                      const SizedBox(height: 2),
                      Text(_permSummary,
                          style: TextStyle(
                              fontSize: 12, height: 1.35, color: kGray)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (_bgPerm != null && !_permHasProblem)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: kBlue.withOpacity(0.10),
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text('全部已启用',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: kBlue)),
                  )
                else if (_bgPerm != null)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.orange.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text('有未启用',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.warnText)),
                  ),
                const SizedBox(width: 4),
                Icon(
                    (_permExpanded ?? _permHasProblem) || _searching
                        ? Icons.expand_more
                        : Icons.chevron_right,
                    size: 18,
                    color: kGray),
              ]),
            ),
          ),
        ),
        if ((_permExpanded ?? _permHasProblem) || _searching) ...[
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
                final ok = await BackgroundGen.requestNotificationPermission();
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
            title: '相册权限',
            subtitle: '保存到相册与从相册导入需要；点按申请，系统不再弹框时跳转应用设置',
            enabled: _bgPerm?.media,
            onTap: () async {
              final ok = await BackgroundGen.requestMediaPermission();
              await _loadBgPerm();
              if (mounted && !ok) {
                _snack('相册权限未授予，正在跳转应用设置手动开启');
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
            neutralAction: true,
            onTap: () async {
              if (_bgPerm?.isXiaomi == true) {
                await BackgroundGen.openAutostartSettings();
              } else {
                await BackgroundGen.openAppSettings();
              }
            },
          ),
          if (_permHasProblem)
            _pad(Text(
                '后台保活说明：后台生成靠前台服务常驻通知保活，生成期间通知栏会显示进度。澎湃 OS 还建议：设置 → 应用设置 → 本应用 → 省电策略选「无限制」，并在最近任务界面下拉给本应用加锁，避免被一键清理杀掉。',
                style: TextStyle(fontSize: 12, height: 1.45, color: kGray))),
        ],
      ]),
      _section('保存与导出', children: [
        _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('默认格式', style: TextStyle(fontSize: 15)),
          const SizedBox(height: 4),
          Text('保存到相册与导出文件都按此格式；超分图转码不带元数据',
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
        settingDivider,
        _pad(Column(children: [
          Row(children: [
            const Text('导出质量', style: TextStyle(fontSize: 15)),
            const Spacer(),
            Text('${_settings.exportQuality}%',
                style: TextStyle(
                    color: _settings.exportFormat == 'png' ? kGray : kBlue,
                    fontFeatures: [FontFeature.tabularFigures()])),
          ]),
          if (_settings.exportFormat == 'png') ...[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: Text('PNG 无损保存，无需质量；切 JPG / WebP 后可调',
                  style: TextStyle(fontSize: 12, color: kGray)),
            ),
          ],
          _dimmed(
            _settings.exportFormat == 'png',
            Slider(
              value: _settings.exportQuality.toDouble(),
              min: 50,
              max: 100,
              divisions: 50,
              activeColor: kBlue,
              onChanged: _settings.exportFormat == 'png'
                  ? null
                  : (v) {
                      _settings.exportQuality = v.round();
                      setState(() {});
                    },
              onChangeEnd: (_) => _saveSettings(),
            ),
          ),
          _sliderEnds('50% · 小体积', '100% · 高画质'),
        ])),
        settingDivider,
        _pad(Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('自动超分', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 4),
              Text(
                  _settings.autoUpscale
                      ? '开${_settings.autoUpscaleStrip ? ' · 同时擦除' : ''} · ${kUpscaleModels.firstWhere((m) => m.dirName == _settings.upscaleModel, orElse: () => kUpscaleModels.first).label} x${_settings.upscaleScale}；每张生成多花时间与存储，在图片的超分面板里修改'
                      : '关；在图片的超分面板里开启，生成后自动放大（本地运行，不耗 Anlas）',
                  style: TextStyle(fontSize: 12.5, color: kGray)),
            ]),
          ),
        ])),
      ]),
      _section('超分模型', children: [
        _pad(Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('可选模型占用', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 4),
              Text(
                  '可选模型共占用 ${_fmtBytes(_srBytes.values.fold(0, (a, b) => a + b))}；'
                  '内置模型随应用安装，不可删除。删除已选模型不改选择，'
                  '下次超分会自动重新下载。',
                  style: TextStyle(fontSize: 12.5, color: kGray)),
            ]),
          ),
        ])),
        for (final m in kUpscaleModels.where((m) => m.downloadable)) ...[
          settingDivider,
          _srModelRow(m),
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
                style: TextStyle(
                    color: _settings.completionEnabled ? kBlue : kGray)),
          ]),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
                _settings.completionEnabled
                    ? '键盘弹出时自动收至 2 行，保编辑行可见；无键盘时按此高度'
                    : '智能补全已关闭，开启后可调高度',
                style: TextStyle(fontSize: 12, color: kGray)),
          ),
          _dimmed(
            !_settings.completionEnabled,
            Slider(
              value: _settings.suggestionCount.toDouble(),
              min: 4,
              max: 8,
              divisions: 4,
              activeColor: kBlue,
              onChanged: _settings.completionEnabled
                  ? (v) {
                      _settings.suggestionCount = v.round();
                      setState(() {});
                    }
                  : null,
              onChangeEnd: (_) => _saveSettings(),
            ),
          ),
          _sliderEnds('4 行', '8 行'),
        ])),
        settingDivider,
        SettingSwitchRow(
          title: '显示中文译名',
          subtitle: _settings.completionEnabled ? null : '智能补全已关闭，开启后生效',
          value: _settings.showCnName,
          onChanged: _settings.completionEnabled
              ? (v) {
                  _settings.showCnName = v;
                  _saveSettings();
                }
              : null,
        ),
        settingDivider,
        SettingSwitchRow(
          title: '显示热度',
          subtitle: _settings.completionEnabled ? null : '智能补全已关闭，开启后生效',
          value: _settings.showHeat,
          onChanged: _settings.completionEnabled
              ? (v) {
                  _settings.showHeat = v;
                  _saveSettings();
                }
              : null,
        ),
        settingDivider,
        SettingSwitchRow(
          title: '启用法典补全',
          subtitle: _settings.completionEnabled
              ? '已导入法典词条时在补全里带「法典」标出现'
              : '智能补全已关闭，开启后生效',
          value: _settings.codexEnabled,
          onChanged: _settings.completionEnabled
              ? (v) {
                  _settings.codexEnabled = v;
                  _saveSettings();
                }
              : null,
        ),
        settingDivider,
        // 词库管理低频大块默认折叠（P0-5），状态摘要一行，展开态记住
        InkWell(
          onTap: () => _toggleCollapsed('词库管理'),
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
                      const Text('词库管理',
                          style: TextStyle(fontSize: 15, letterSpacing: -0.15)),
                      const SizedBox(height: 2),
                      Text(
                          '对照表 ${DictManager.instance.downloaded ? '已下载' : '未下载'} · '
                          'amenorira ${AmenoriraManager.instance.downloaded ? '已下载' : '未下载'} · '
                          '拼音 ${PinyinDataManager.instance.downloaded ? '已下载' : '未下载'} · '
                          'ECDICT ${EcdictManager.instance.downloaded ? '已下载' : '未下载'} · '
                          '法典 ${CodexManager.instance.count > 0 ? '${CodexManager.instance.count} 条' : '未导入'}',
                          style: TextStyle(
                              fontSize: 12, height: 1.35, color: kGray)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Icon(
                    (!_isCollapsed('词库管理') || _searching)
                        ? Icons.expand_more
                        : Icons.chevron_right,
                    size: 18,
                    color: kGray),
              ]),
            ),
          ),
        ),
        if (!_isCollapsed('词库管理') || _searching) ...[
          settingDivider,
          _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Danbooru 中英对照表', style: TextStyle(fontSize: 15)),
            const SizedBox(height: 3),
            Text(
              _dictStatus ??
                  (DictManager.instance.downloaded
                      ? '完整版已下载 · ${DictManager.instance.count} 条标签${DictManager.instance.downloadedAt != null ? ' · ${DictManager.instance.downloadedAt!.month}/${DictManager.instance.downloadedAt!.day} 更新' : ''}'
                      : '内置精简词库可用；完整版约 25MB、34 万+ 标签、每日更新'),
              style: TextStyle(fontSize: 12, height: 1.4, color: kGray),
            ),
            const SizedBox(height: 10),
            if (_dictProgress != null) ...[
              LinearProgressIndicator(
                value: _dictProgress,
                minHeight: 6,
                backgroundColor: AppColors.fillSolid,
                color: kBlue,
                borderRadius: BorderRadius.circular(3),
              ),
              const SizedBox(height: 8),
              Text('下载中 ${(_dictProgress! * 100).toStringAsFixed(0)}%',
                  style: TextStyle(
                      fontSize: 12,
                      color: kGray,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(height: 8),
            ],
            _dictButtons(
              downloaded: DictManager.instance.downloaded,
              busy: _dictProgress != null,
              downloadLabel: '下载完整版',
              onDownload: _downloadDict,
              onCheck: _checkDictUpdate,
            ),
          ])),
          settingDivider,
          _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('amenorira 中文标签库', style: TextStyle(fontSize: 15)),
            const SizedBox(height: 3),
            Text(
              _ameStatus ??
                  (AmenoriraManager.instance.downloaded
                      ? '已下载 · ${AmenoriraManager.instance.count} 条标签${AmenoriraManager.instance.downloadedAt != null ? ' · ${AmenoriraManager.instance.downloadedAt!.month}/${AmenoriraManager.instance.downloadedAt!.day} 更新' : ''} · 含别名与注释，离线可用'
                      : '约 10MB、10 万+ 标签，中文译名详细，含中日英别名与一句注释；对照表条数更多（34 万+）但只有译名'),
              style: TextStyle(fontSize: 12, height: 1.4, color: kGray),
            ),
            const SizedBox(height: 10),
            if (_ameProgress != null) ...[
              LinearProgressIndicator(
                value: _ameProgress,
                minHeight: 6,
                backgroundColor: AppColors.fillSolid,
                color: kBlue,
                borderRadius: BorderRadius.circular(3),
              ),
              const SizedBox(height: 8),
              Text(
                  _ameProgress! < 0.8
                      ? '下载中 ${(_ameProgress! * 100).toStringAsFixed(0)}%'
                      : '解析入库中…',
                  style: TextStyle(
                      fontSize: 12,
                      color: kGray,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(height: 8),
            ],
            _dictButtons(
              downloaded: AmenoriraManager.instance.downloaded,
              busy: _ameProgress != null,
              downloadLabel: '下载标签库',
              onDownload: _downloadAme,
              onCheck: _checkAmeUpdate,
            ),
            const SizedBox(height: 14),
            const Text('补全词库来源', style: TextStyle(fontSize: 15)),
            const SizedBox(height: 3),
            Text('合并时同名标签优先 amenorira（译名/注释更全）；未下载的来源自动跳过',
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
          _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('拼音数据（pinyin-data）', style: TextStyle(fontSize: 15)),
            const SizedBox(height: 3),
            Text(
              _pyStatus ??
                  (PinyinDataManager.instance.downloaded
                      ? '已下载 · ${PinyinDataManager.instance.count} 字${PinyinDataManager.instance.version.isNotEmpty ? ' · 版本 ${PinyinDataManager.instance.version}' : ''}${PinyinDataManager.instance.downloadedAt != null ? ' · ${PinyinDataManager.instance.downloadedAt!.month}/${PinyinDataManager.instance.downloadedAt!.day} 更新' : ''} · 多音字/生僻字全读音，补全全拼与首字母离线可用'
                      : '约 1MB、4 万+ 汉字含多音字全部读音；下载后标签库中文译名可按拼音全拼/首字母补全（提示词与灵感图库搜索）'),
              style: TextStyle(fontSize: 12, height: 1.4, color: kGray),
            ),
            const SizedBox(height: 10),
            if (_pyProgress != null) ...[
              LinearProgressIndicator(
                value: _pyProgress,
                minHeight: 6,
                backgroundColor: AppColors.fillSolid,
                color: kBlue,
                borderRadius: BorderRadius.circular(3),
              ),
              const SizedBox(height: 8),
              Text(
                  _pyProgress! < 0.8
                      ? '下载中 ${(_pyProgress! * 100).toStringAsFixed(0)}%'
                      : '解析中…',
                  style: TextStyle(
                      fontSize: 12,
                      color: kGray,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(height: 8),
            ],
            _dictButtons(
              downloaded: PinyinDataManager.instance.downloaded,
              busy: _pyProgress != null,
              downloadLabel: '下载拼音数据',
              onDownload: _downloadPinyin,
              onCheck: _checkPinyinUpdate,
            ),
          ])),
          settingDivider,
          _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('ECDICT 英汉词典（替补）', style: TextStyle(fontSize: 15)),
            const SizedBox(height: 3),
            Text(
              _ecStatus ??
                  (EcdictManager.instance.downloaded
                      ? '已下载 · ${EcdictManager.instance.count} 条词条${EcdictManager.instance.downloadedAt != null ? ' · ${EcdictManager.instance.downloadedAt!.month}/${EcdictManager.instance.downloadedAt!.day} 更新' : ''} · 离线可用'
                      : '约 66MB 下载、入库约 40 万词条；标签无中文译名时替补释义（不覆盖标签库译名），补全可中文反查英文词，长按补全行/详情标签看释义'),
              style: TextStyle(fontSize: 12, height: 1.4, color: kGray),
            ),
            const SizedBox(height: 10),
            if (_ecProgress != null) ...[
              LinearProgressIndicator(
                value: _ecProgress,
                minHeight: 6,
                backgroundColor: AppColors.fillSolid,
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
                  style: TextStyle(
                      fontSize: 12,
                      color: kGray,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(height: 8),
            ],
            _dictButtons(
              downloaded: EcdictManager.instance.downloaded,
              busy: _ecProgress != null,
              downloadLabel: '下载词典',
              onDownload: _downloadEcdict,
              onCheck: _checkEcdictUpdate,
            ),
          ])),
          settingDivider,
          SettingSwitchRow(
            title: '词库自动更新',
            subtitle: _settings.completionEnabled ? null : '智能补全已关闭，开启后生效',
            value: _settings.autoUpdateDict,
            onChanged: _settings.completionEnabled
                ? (v) {
                    _settings.autoUpdateDict = v;
                    _saveSettings();
                  }
                : null,
          ),
          settingDivider,
          _pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('NovelAI 法典（自行下载导入）', style: TextStyle(fontSize: 15)),
            const SizedBox(height: 3),
            Text(
                _codexStatus ??
                    (CodexManager.instance.count > 0
                        ? '已导入 ${CodexManager.instance.count} 条词条，补全与预设可搜，带「法典」标'
                        : '词条与数据汇编有版权限制，本应用不内置、不打包分发；请自行下载数据包后在此导入'),
                style: TextStyle(fontSize: 12, height: 1.4, color: kGray)),
            const SizedBox(height: 10),
            _accountField(_codexUrl, '法典数据包 URL（JSON）', hint: '粘贴你自行下载的数据包直链'),
            Row(children: [
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: kBlue),
                    onPressed: _codexBusy ? null : _importCodexUrl,
                    child: const Text('URL 导入', maxLines: 1),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: OutlinedButton(
                    onPressed: _codexBusy ? null : _importCodexFile,
                    child: const Text('本地 JSON', maxLines: 1),
                  ),
                ),
              ),
              if (CodexManager.instance.count > 0) ...[
                const SizedBox(width: 6),
                SizedBox(
                  height: 40,
                  child: TextButton(
                    onPressed: () async {
                      await CodexManager.instance.clear();
                      if (mounted) {
                        setState(() => _codexStatus = '法典词条已清除');
                      }
                    },
                    child: const Text('清除', maxLines: 1),
                  ),
                ),
              ],
            ]),
          ])),
        ],
      ]),
      _section('灵感图库',
          innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('图库账户',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
            ),
            const SizedBox(height: 6),
            Text(
                'Danbooru ${_danSaved ? '已登录' : '未登录'} · Gelbooru ${_gelSaved ? '已登录' : '未登录'}。在灵感图库右上角点头像可登录、同步收藏、退出；API Key 只存本机安全存储，两站机制分开。',
                style: TextStyle(fontSize: 12, height: 1.5, color: kGray)),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 40,
              child: OutlinedButton(
                onPressed: widget.onOpenExplore,
                child: const Text('去灵感图库管理 ›', maxLines: 1),
              ),
            ),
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
              child: Text('默认分级（双站）', style: TextStyle(fontSize: 15)),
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
              selected: _settings.exploreRatingFor(_settings.exploreSource),
              onChanged: (v) {
                _settings.setExploreRating('danbooru', v);
                _settings.setExploreRating('gelbooru', v);
                _saveSettings();
                setState(() {});
              },
            ),
            const SizedBox(height: 6),
            Text('图库里改分级/排序/搜索词会按 Danbooru、Gelbooru 分开记住；这里改的是双站默认值。',
                style: TextStyle(fontSize: 12, height: 1.5, color: kGray)),
            const SizedBox(height: 14),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('默认排序（双站）', style: TextStyle(fontSize: 15)),
            ),
            const SizedBox(height: 8),
            DragSegmented<String>(
              items: const [
                ('new', '最新'),
                ('score', '评分'),
                ('fav', '收藏数'),
                ('random', '随机'),
              ],
              selected: _settings.exploreSortFor(_settings.exploreSource),
              onChanged: (v) {
                _settings.setExploreSort('danbooru', v);
                _settings.setExploreSort('gelbooru', v);
                _saveSettings();
                setState(() {});
              },
            ),
            const SizedBox(height: 8),
            SettingSwitchRow(
              title: '去除审查标签',
              subtitle: '复制/一键生图时去掉 censored、马赛克等审查标签，rating: 分级标签始终去掉',
              value: _settings.exploreStripCensor,
              onChanged: (v) {
                _settings.exploreStripCensor = v;
                _saveSettings();
                setState(() {});
              },
            ),
            SettingSwitchRow(
              title: '复制包含画师',
              subtitle: '详情一键生图/复制默认带 artist: 画师标签',
              value: _settings.exploreInclArtist,
              onChanged: (v) {
                _settings.exploreInclArtist = v;
                _saveSettings();
                setState(() {});
              },
            ),
            SettingSwitchRow(
              title: '复制包含版权',
              subtitle: '详情一键生图/复制默认带版权标签',
              value: _settings.exploreInclCopyright,
              onChanged: (v) {
                _settings.exploreInclCopyright = v;
                _saveSettings();
                setState(() {});
              },
            ),
            SettingSwitchRow(
              title: '复制包含元数据',
              subtitle: '详情一键生图/复制默认带元数据标签',
              value: _settings.exploreInclMeta,
              onChanged: (v) {
                _settings.exploreInclMeta = v;
                _saveSettings();
                setState(() {});
              },
            ),
          ]),
      _section('日志', children: [
        ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          title: const Text('查看 / 导出日志', style: TextStyle(fontSize: 15)),
          subtitle: Text('记录账户查询、生成与错误，可导出发给开发者修复；不含 Token 原文',
              style: TextStyle(fontSize: 12, color: kGray)),
          trailing: Icon(Icons.chevron_right, color: kGray),
          onTap: () => Navigator.push(
              context, MaterialPageRoute(builder: (_) => const LogPage())),
        ),
      ]),
      _section('版本更新', children: [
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
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          title: const Text('检查更新', style: TextStyle(fontSize: 15)),
          subtitle: Text('当前 v$kAppVersion · 从 GitHub Release 下载安装',
              style: TextStyle(fontSize: 12, color: kGray)),
          trailing: Icon(Icons.chevron_right, color: kGray),
          onTap: _manualCheckUpdate,
        ),
      ]),
      _section('关于',
          innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          children: [
            if (_settings.showMascot) ...[
              MascotAboutCard(onCopyColor: _snack),
              const SizedBox(height: 16),
            ],
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('水苍玉 v$kAppVersion'),
              subtitle: Text(
                  '仓库：github.com/whjwwo/novelai-client\n数据源致谢：ffdkj Danbooru 中英对照表（MIT）、amenorira danbooru-tags-data-zh 中文标签库、mozillazg pinyin-data 拼音数据、skywind3000 ECDICT 英汉词典、AgIzT NovelAI-Tag 法典（用户自行下载）、Danbooru、Gelbooru'),
            ),
          ]),
    ];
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
                  backgroundColor: AppColors.fillSolid,
                  fixedSize: const Size(34, 34),
                  minimumSize: const Size(34, 34),
                  padding: EdgeInsets.zero),
              onPressed: () => Navigator.pop(context),
              icon: Icon(Icons.close, size: 17, color: kGray),
            ),
          ),
        ],
      ),
      // 固定区只剩搜索一行（标题在 AppBar），快捷胶囊改为列表内目录（P0-3）
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
          child: Column(children: [
            TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜索设置，如：深色 / 步数 / 法典',
                prefixIcon: Icon(Icons.search, size: 19, color: kGray),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除搜索',
                        icon: Icon(Icons.cancel, size: 18, color: kGray),
                        onPressed: () => setState(() {
                          _searchCtrl.clear();
                          _query = '';
                        }),
                      ),
                filled: true,
                fillColor: AppColors.fillSolid,
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            if (_searching)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Row(children: [
                  Text('找到 $_matchCount 项',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: kBlue)),
                  const SizedBox(width: 8),
                  Text('命中行已高亮，其余已折叠',
                      style: TextStyle(fontSize: 12, color: kGray)),
                ]),
              ),
          ]),
        ),
        Expanded(
          child: Stack(children: [
            if (_searching && _matchCount == 0)
              Positioned.fill(
                child: AppEmptyState(
                  icon: Icons.search_off,
                  title: '没有找到「$_query」相关设置',
                  message: '换个关键词试试，如深色、步数、权限、法典。',
                  actionLabel: '清除搜索',
                  onAction: () => setState(() {
                    _searchCtrl.clear();
                    _query = '';
                  }),
                ),
              )
            else
              ListView(
                controller: _scrollCtrl,
                physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics()),
                cacheExtent: 4000,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 44),
                children: [
                  if (!_searching) ...[
                    const SizedBox(height: 8),
                    FadeScrollRow(spacing: 8, children: [
                      for (final (label, title) in _directory)
                        Pressable(
                          semanticLabel: '跳到$title',
                          onTap: () => _jumpTo(title),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: AppColors.fillSolid,
                              border: Border.all(color: AppColors.line),
                              borderRadius:
                                  BorderRadius.circular(AppRadius.pill),
                            ),
                            child: Text(label,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: kGray)),
                          ),
                        ),
                    ]),
                  ],
                  ...sections,
                ],
              ),
            if (_showTop)
              Positioned(
                right: 16,
                bottom: 18,
                child: Material(
                  color: AppColors.cardSolid,
                  shape: CircleBorder(side: BorderSide(color: AppColors.line)),
                  elevation: 3,
                  child: IconButton(
                    tooltip: '回到顶部',
                    icon: Icon(Icons.arrow_upward, size: 18, color: kGray),
                    onPressed: () => _scrollCtrl.animateTo(0,
                        duration: const Duration(milliseconds: 420),
                        curve: Curves.easeOutCubic),
                  ),
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}
