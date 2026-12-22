part of 'main.dart';

// 由 main.dart 机械拆分（P1 降回归风险），与主页共享私有符号。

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
  final _searchCtrl = TextEditingController();
  String _query = '';

  /// 分组搜索关键词：搜行标题/常用词也能定位到分组。
  static const _sectionKeywords = <String, String>{
    'NovelAI 账号': '账号 token 登录 添加 切换 anlas 额度',
    'API 站点': 'api 站点 官方 第三方 自定义 地址 url 代理',
    '生成与显示': '主题 深色 浅色 外观 取消 额度 圆点 氛围 悬浮 流式 看板娘 刷新率 尺寸 步数 显示',
    '后台生成': '后台 通知 权限 电池 白名单 自启动 保活 锁屏',
    '保存与导出': '保存 导出 格式 png jpg webp 质量 相册',
    '智能补全': '补全 词库 字典 法典 拼音 译名 热度 danbooru amenorira ecdict 下载',
    '灵感图库': '灵感 图库 来源 分级 danbooru gelbooru 账户',
    '日志': '日志 导出 错误 记录 log',
    '版本更新': '更新 版本 预览版 正式版 检查 github 下载 安装',
    '关于': '关于 版本 仓库 致谢 水苍玉',
  };

  bool _sectionVisible(String title) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return title.toLowerCase().contains(q) ||
        (_sectionKeywords[title] ?? '').contains(q);
  }

  bool get _anySectionVisible =>
      _sectionKeywords.keys.any(_sectionVisible);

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
                color: enabled == true
                    ? kBlue.withOpacity(0.10)
                    : AppColors.orange.withOpacity(0.12),
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text(
                enabled == null ? '检测中' : (enabled ? '已启用' : '未启用'),
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: enabled == true ? kBlue : AppColors.warnText),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 18, color: kGray),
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
    _searchCtrl.dispose();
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
          fillColor: kCard,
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
    if (!_sectionVisible(title)) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 22, 16, 7),
        child: Text(title,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.6,
                color: AppColors.ink2)),
      ),
      Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: AppColors.capsule,
          borderRadius: BorderRadius.circular(AppRadius.xl),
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
              icon: Icon(Icons.close, size: 17, color: kGray),
            ),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
          child: Column(children: [
            TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜索设置，如：深色 / 权限 / 更新',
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
                fillColor: AppColors.fill,
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 8),
            FadeScrollRow(spacing: 8, children: [
              for (final kw in const ['更新', '权限', '日志', '深色', '补全', '导出'])
                Pressable(
                  semanticLabel: '搜索$kw',
                  onTap: () => setState(() {
                    _searchCtrl.text = kw;
                    _query = kw;
                  }),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: _query == kw
                          ? kBlue.withOpacity(0.12)
                          : AppColors.fill,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text(kw,
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _query == kw ? kBlue : kGray)),
                  ),
                ),
            ]),
          ]),
        ),
        Expanded(
          child: !_anySectionVisible
              ? AppEmptyState(
                  icon: Icons.search_off,
                  title: '没有找到「$_query」相关设置',
                  message: '换个关键词试试，如深色、权限、更新、补全。',
                  actionLabel: '清除搜索',
                  onAction: () => setState(() {
                    _searchCtrl.clear();
                    _query = '';
                  }),
                )
              : ListView(
                  physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics()),
                  cacheExtent: 600,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 44),
                  children: [
          _section('NovelAI 账号',
              innerPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              children: [
                if (accounts.isEmpty)
                  Align(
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
                Text('Token 只保存在本机安全存储，界面掩码显示，不会上传第三方，也不会写进源码。长按账号胶囊拖动可切换。',
                    style: TextStyle(fontSize: 12, color: kGray)),
              ]),
          _section('API 站点', children: [
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('请求发送到', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 4),
              Text('当前：${ApiSite.label}（${ApiSite.base}）',
                  style: TextStyle(fontSize: 12.5, color: kGray)),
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
              Text(
                  '风险提示：选择第三方站点后，你的 Token 与提示词会发送给该站点运营方，对方理论上可留存或滥用；额度查询等官方接口第三方可能不支持（生成不受影响）。默认官方，仅在你主动选择时启用，账号安全风险自担。',
                  style: TextStyle(fontSize: 12, height: 1.45, color: kGray)),
            ])),
          ]),
          _section('生成与显示', children: [
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('圆点显示数量', style: TextStyle(fontSize: 15)),
              const SizedBox(height: 4),
              Text('圆点窗口随当前图滑动，当前胶囊居中',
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
            _pad(Text(
                '说明：后台生成靠前台服务常驻通知保活，生成期间通知栏会显示进度。澎湃 OS 还建议：设置 → 应用设置 → 本应用 → 省电策略选「无限制」，并在最近任务界面下拉给本应用加锁，避免被一键清理杀掉。',
                style: TextStyle(fontSize: 12, height: 1.45, color: kGray))),
          ]),
          _section('保存与导出', children: [
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
            if (_settings.exportFormat != 'png') ...[
              settingDivider,
              _pad(Column(children: [
                Row(children: [
                  const Text('导出质量', style: TextStyle(fontSize: 15)),
                  const Spacer(),
                  Text('${_settings.exportQuality}',
                      style: TextStyle(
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
                    style: TextStyle(color: kBlue)),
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
                style: TextStyle(fontSize: 12, height: 1.4, color: kGray),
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
                    style: TextStyle(
                        fontSize: 12,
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
                style: TextStyle(fontSize: 12, height: 1.4, color: kGray),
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
                    style: TextStyle(
                        fontSize: 12,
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
            _pad(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
                  backgroundColor: kCard,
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
                style: TextStyle(fontSize: 12, height: 1.4, color: kGray),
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
                    style: TextStyle(
                        fontSize: 12,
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
                  style: TextStyle(fontSize: 12, height: 1.4, color: kGray)),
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
                  Icon(Icons.explore_outlined, color: kBlue, size: 20),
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
                    style: TextStyle(fontSize: 12, height: 1.5, color: kGray)),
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
                  leading: Icon(Icons.receipt_long_outlined, color: kBlue),
                  title:
                      const Text('查看 / 导出日志', style: TextStyle(fontSize: 15)),
                  subtitle: Text('记录账户查询、生成与错误，可导出发给开发者修复；不含 Token 原文',
                      style: TextStyle(fontSize: 12, color: kGray)),
                  trailing: Icon(Icons.chevron_right, color: kGray),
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
                  leading: Icon(Icons.system_update_outlined, color: kBlue),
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
        ),
      ]),
    );
  }
}
