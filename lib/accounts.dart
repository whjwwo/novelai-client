import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'app_log.dart';
import 'drag_select.dart';

import 'theme.dart';

// 与 main.dart 顶部常量同值，但用私有命名，避免 main.dart 同时
// import 本文件时 kBlue 等名字冲突（与 drag_select.dart 的做法一致）。
Color get _kBlue => AppColors.blue; // getter：随深浅色板切换，不快照
Color get _kBlueDark => AppColors.blueDeep; // getter：随深浅色板切换，不快照
Color get _kBlueTint => AppColors.blueTint; // getter：随深浅色板切换，不快照
Color get _kInk => AppColors.ink; // getter：随深浅色板切换，不快照
Color get _kGray => AppColors.ink2; // getter：随深浅色板切换，不快照
Color get _kSeparator => AppColors.separator; // getter：随深浅色板切换，不快照
class NovelAiAccount {
  final String id;
  final String name;
  final String token;

  const NovelAiAccount({
    required this.id,
    required this.name,
    required this.token,
  });

  /// 掩码显示：只露尾 4 位，如 `••••a1b2`；token 过短时不露原文。
  String get masked {
    if (token.isEmpty) return '未设置';
    if (token.length <= 4) return '••••';
    return '••••${token.substring(token.length - 4)}';
  }

  NovelAiAccount copyWith({String? id, String? name, String? token}) {
    return NovelAiAccount(
      id: id ?? this.id,
      name: name ?? this.name,
      token: token ?? this.token,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'token': token,
      };

  factory NovelAiAccount.fromJson(Map<String, dynamic> json) {
    return NovelAiAccount(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      token: json['token']?.toString() ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NovelAiAccount &&
      other.id == id &&
      other.name == name &&
      other.token == token;

  @override
  int get hashCode => Object.hash(id, name, token);

  @override
  String toString() => 'NovelAiAccount(id: $id, name: $name, token: $masked)';
}

/// 单个账号的订阅状态缓存（列表摘要 + 面板共用）。
class AccountStatus {
  final Subscription? sub;
  final String? error;
  final DateTime? updatedAt;
  final bool loading;
  const AccountStatus({this.sub, this.error, this.updatedAt, this.loading = false});

  String get summary {
    if (loading && sub == null) return '查询中…';
    if (error != null && sub == null) return '查询失败：$error';
    final s = sub;
    if (s == null) return '尚未查询';
    final extra = s.purchasedPercent > 0
        ? ' +${s.purchasedPercent.toStringAsFixed(0)}%'
        : '';
    return '${s.tierName} · Anlas ${s.anlas} · V5 ${s.usagePercent.toStringAsFixed(0)}%$extra';
  }
}

/// 全部账号状态缓存，变更时通知监听者（账户面板/设置列表实时刷新）。
class AccountStatusStore {
  AccountStatusStore._();
  static final AccountStatusStore instance = AccountStatusStore._();
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final Map<String, AccountStatus> _map = {};

  AccountStatus? of(String id) => _map[id];

  void set(String id, AccountStatus status) {
    _map[id] = status;
    revision.value++;
  }

  void remove(String id) {
    if (_map.remove(id) != null) revision.value++;
  }
}

/// 安全存储最小接口（审计 P1-7）：生产走 flutter_secure_storage，
/// 单测注入内存实现，覆盖迁移/删光清 legacy 等高风险路径。
abstract class SecureKv {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureKv implements SecureKv {
  // 与 main.dart 相同的默认构造，保证能读到旧版写的 novelai_token。
  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _secure.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _secure.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _secure.delete(key: key);
}

/// 多账号管理单例，持久化在 flutter_secure_storage：
/// - `novelai_accounts`：账号 JSON list；
/// - `novelai_active_account`：当前账号 id（无账号时删除该 key）。
///
/// 首次 [init] 若新 key 不存在而旧版单账号 key `novelai_token` 有值，
/// 迁移为「主账号」并设为当前；旧 key 暂时保留（回退旧版仍可用），
/// 但用户删光账号时一并删除（审计 P1-3），不留凭据残留。
/// 只有新 key 从未写过时才迁移：用户删光账号后写下的是 `[]`，
/// 再次启动不会把旧 token 复活回来。
class AccountManager {
  AccountManager._([SecureKv? kv]) : _secure = kv ?? FlutterSecureKv();

  static final AccountManager instance = AccountManager._();

  factory AccountManager() => instance;

  /// 单测注入内存 SecureKv 用（不碰单例状态）。
  factory AccountManager.forTest(SecureKv kv) => AccountManager._(kv);

  static const String accountsKey = 'novelai_accounts';
  static const String activeKey = 'novelai_active_account';
  static const String legacyTokenKey = 'novelai_token';
  static const String _accountsKey = accountsKey;
  static const String _activeKey = activeKey;
  static const String _legacyTokenKey = legacyTokenKey;

  final SecureKv _secure;

  List<NovelAiAccount> _accounts = <NovelAiAccount>[];
  String? _activeId;
  bool _initialized = false;
  int _idCounter = 0;

  bool get initialized => _initialized;

  /// 全部账号（只读视图，顺序即添加顺序）。
  List<NovelAiAccount> get accounts =>
      List<NovelAiAccount>.unmodifiable(_accounts);

  String? get activeId => _activeId;

  /// 当前账号；无账号时为 null。
  NovelAiAccount? get active {
    final id = _activeId;
    if (id == null) return null;
    for (final account in _accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  /// 当前账号的 token；无账号时为 null。
  String? get activeToken => active?.token;

  /// 启动时调用一次：读账号列表与当前 id，必要时迁移旧 token。
  /// 重复调用直接返回，不会覆盖内存中已变更的状态。
  Future<void> init() async {
    if (_initialized) return;
    final raw = await _secure.read(_accountsKey);
    if (raw == null) {
      // 新 key 从未写过：尝试迁移旧版单账号 token。
      final legacy = await _secure.read(_legacyTokenKey);
      if (legacy != null && legacy.trim().isNotEmpty) {
        final account = NovelAiAccount(
          id: _newId(),
          name: '主账号',
          token: legacy.trim(),
        );
        _accounts = <NovelAiAccount>[account];
        _activeId = account.id;
        await _persist();
        // 旧 key 暂保留供回退；删光账号时在 remove() 一并删除（P1-3）。
      } else {
        _accounts = <NovelAiAccount>[];
        _activeId = null;
      }
    } else {
      _accounts = decodeAccounts(raw);
      final savedActive = await _secure.read(_activeKey);
      if (savedActive != null &&
          _accounts.any((account) => account.id == savedActive)) {
        _activeId = savedActive;
      } else {
        // 当前 id 缺失或已失效：回落到第一个账号（没有则 null）。
        _activeId = _accounts.isEmpty ? null : _accounts.first.id;
      }
    }
    _initialized = true;
  }

  /// 新增账号并设为当前，返回新账号。name 为空时自动命名「账号 N」。
  Future<NovelAiAccount> add(String name, String token) async {
    final trimmedName = name.trim();
    final account = NovelAiAccount(
      id: _newId(),
      name: trimmedName.isEmpty ? '账号 ${_accounts.length + 1}' : trimmedName,
      token: token.trim(),
    );
    _accounts = <NovelAiAccount>[..._accounts, account];
    _activeId = account.id;
    await _persist();
    AppLog.instance
        .info('账户', '添加账号「${account.name}」Token ${account.masked}，已设为当前');
    return account;
  }

  /// 切换当前账号；id 不存在时不做任何事。
  Future<void> switchTo(String id) async {
    if (!_accounts.any((account) => account.id == id)) return;
    if (_activeId == id) return;
    _activeId = id;
    await _persist();
    AppLog.instance.info('账户', '切换到账号「${active?.name}」Token ${active?.masked}');
  }

  /// 删除账号；删的是当前账号时自动切到第一个，删光后当前为 null。
  Future<void> remove(String id) async {
    final wasActive = _activeId == id;
    final before = _accounts.length;
    _accounts =
        _accounts.where((account) => account.id != id).toList(growable: false);
    if (_accounts.length == before) return; // id 不存在
    if (wasActive) {
      _activeId = _accounts.isEmpty ? null : _accounts.first.id;
    }
    AccountStatusStore.instance.remove(id);
    await _persist();
    if (_accounts.isEmpty) {
      // 审计 P1-3：删光账号一并删旧版 legacy token，不留凭据残留。
      try {
        await _secure.delete(_legacyTokenKey);
      } catch (e) {
        AppLog.instance.warn('账户', '删除旧版 Token 残留失败：${e.runtimeType}');
      }
    }
    AppLog.instance.info('账户', '删除账号，剩余 ${_accounts.length} 个');
  }

  /// 更新某账号的 token；id 不存在时不做任何事。
  Future<void> updateToken(String id, String token) async {
    var changed = false;
    _accounts = _accounts.map((account) {
      if (account.id != id) return account;
      changed = true;
      return account.copyWith(token: token.trim());
    }).toList(growable: false);
    if (!changed) return;
    await _persist();
  }

  /// 改名并持久化（与账号列表同一 secure storage key）；空名或 id 不存在时不做任何事。
  /// 顺带 bump 状态 revision，账户面板（监听 revision）头部名字随之刷新。
  Future<void> rename(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    var changed = false;
    _accounts = _accounts.map((account) {
      if (account.id != id) return account;
      changed = true;
      return account.copyWith(name: trimmed);
    }).toList(growable: false);
    if (!changed) return;
    await _persist();
    AccountStatusStore.instance.revision.value++;
    AppLog.instance.info('账户', '账号改名为「$trimmed」');
  }

  String _newId() {
    // 时间戳 + 自增计数，并与现有 id 查重，保证唯一。
    var id = '';
    do {
      _idCounter++;
      id = '${DateTime.now().microsecondsSinceEpoch}-$_idCounter';
    } while (_accounts.any((account) => account.id == id));
    return id;
  }

  /// 解码账号列表（单测入口）；损坏时 warn 留面包屑（审计 P1-9），
  /// 按无账号处理不让启动崩掉，下次变更覆盖写回。
  static List<NovelAiAccount> decodeAccounts(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        AppLog.instance.warn('账户', '账号数据格式异常（非列表），按无账号处理');
        return <NovelAiAccount>[];
      }
      final result = <NovelAiAccount>[];
      for (final item in decoded) {
        if (item is Map) {
          final account =
              NovelAiAccount.fromJson(Map<String, dynamic>.from(item));
          // id 为空或重复的条目丢弃，避免切换/删除时对不上。
          if (account.id.isEmpty) continue;
          if (result.any((existing) => existing.id == account.id)) continue;
          result.add(account);
        }
      }
      return result;
    } catch (e) {
      AppLog.instance
          .warn('账户', '账号数据损坏（${e.runtimeType}），按无账号处理');
      return <NovelAiAccount>[];
    }
  }

  Future<void> _persist() async {
    await _secure.write(
      _accountsKey,
      jsonEncode(_accounts.map((account) => account.toJson()).toList()),
    );
    final id = _activeId;
    if (id == null) {
      await _secure.delete(_activeKey);
    } else {
      await _secure.write(_activeKey, id);
    }
  }
}

/// 账号切换区：顶部 [DragChips] 横向点按 / 长按拖动切换，
/// 下方账号列表（名称 + token 掩码 + 当前标记），可添加、可删除、可改名。
///
/// 删除先弹内部确认对话框，用户确认后才回调 [onDelete]；
/// 真正的增删切换由调用方接到 [AccountManager] 后重建本组件。
/// 改名同理优先回调 [onRename]；调用方没接时内部直接走
/// [AccountManager.rename] 并本地覆盖显示名（设置页无需改代码即可改名）。
///
/// [panelMode] 为账户面板专用呈现（审计 P0-6）：面板头已展示当前账号
/// 全量信息，故不画 chip 行；单账号时不画列表卡，只留「添加账号」入口
/// 与该账号的 ⋯ 菜单（改名/删除/重新查询不因此丢失）；多账号才出列表，
/// 且当前账号行只写「当前使用中」，不再重复套餐/Anlas/掩码。
/// 默认 false = 设置页原样（chip + 列表 + 全量摘要），不回归。
class AccountSwitcher extends StatefulWidget {
  final List<NovelAiAccount> accounts;
  final String? activeId;
  final ValueChanged<String> onSwitch;
  final VoidCallback onAdd;
  final ValueChanged<NovelAiAccount> onDelete;

  /// 改名回调（账号, 新名）；null 时内部持久化 + 本地覆盖显示。
  final void Function(NovelAiAccount account, String newName)? onRename;

  /// 「重新查询此账号」回调；null 时 ⋯ 菜单不出现该项（设置页）。
  final ValueChanged<NovelAiAccount>? onRefreshAccount;

  final bool panelMode;

  const AccountSwitcher({
    super.key,
    required this.accounts,
    required this.activeId,
    required this.onSwitch,
    required this.onAdd,
    required this.onDelete,
    this.onRename,
    this.onRefreshAccount,
    this.panelMode = false,
  });

  @override
  State<AccountSwitcher> createState() => _AccountSwitcherState();
}

class _AccountSwitcherState extends State<AccountSwitcher> {
  /// 内部改名（无 onRename 回调）后的显示名覆盖，父级重建传入新名后自然一致。
  final Map<String, String> _renamed = {};

  List<NovelAiAccount> get accounts => widget.accounts;
  String? get activeId => widget.activeId;

  String _displayName(NovelAiAccount account) =>
      _renamed[account.id] ?? account.name;

  Future<void> _renameDialog(NovelAiAccount account) async {
    final controller = TextEditingController(text: _displayName(account));
    final newName = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: AppColors.cardSolid,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.float),
          ),
          title: Text(
            '改名',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: _kInk,
            ),
          ),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 24,
            decoration: const InputDecoration(
              labelText: '账号名称',
              hintText: '如 主账号 / 备用',
              counterText: '',
            ),
            onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('取消', style: TextStyle(color: _kBlue)),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text),
              style: FilledButton.styleFrom(
                backgroundColor: _kBlue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
              child: const Text('保存'),
            ),
          ],
        );
      },
    );
    final trimmed = newName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == _displayName(account)) return;
    if (widget.onRename != null) {
      widget.onRename!(account, trimmed);
    } else {
      await AccountManager.instance.rename(account.id, trimmed);
      if (mounted) setState(() => _renamed[account.id] = trimmed);
    }
  }

  /// ⋯ 菜单：改名 / 重新查询此账号（有回调时）/ 删除账号。
  Widget _accountMenu(NovelAiAccount account) {
    return PopupMenuButton<String>(
      tooltip: '账号操作',
      icon: Icon(Icons.more_horiz, size: 20, color: _kGray),
      color: AppColors.cardSolid,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md)),
      onSelected: (v) {
        if (v == 'rename') _renameDialog(account);
        if (v == 'refresh') widget.onRefreshAccount?.call(account);
        if (v == 'delete') _confirmDelete(context, account);
      },
      itemBuilder: (_) => [
        const PopupMenuItem<String>(
          value: 'rename',
          child: Text('改名'),
        ),
        if (widget.onRefreshAccount != null)
          const PopupMenuItem<String>(
            value: 'refresh',
            child: Text('重新查询此账号'),
          ),
        PopupMenuItem<String>(
          value: 'delete',
          child: Text('删除账号', style: TextStyle(color: AppColors.red)),
        ),
      ],
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    NovelAiAccount account,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: AppColors.cardSolid,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.float),
          ),
          title: Text(
            '删除账号？',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: _kInk,
            ),
          ),
          content: Text(
            '确定删除「${_displayName(account)}」（${account.masked}）吗？此操作不可撤销。',
            style: TextStyle(fontSize: 15, color: _kGray, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text('取消', style: TextStyle(color: _kBlue)),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: _kBlue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
              child: const Text('删除'),
            ),
          ],
        );
      },
    );
    if (confirmed == true) widget.onDelete(account);
  }

  Widget _addButton({String label = '添加'}) {
    return Material(
      color: _kBlueTint,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        onTap: widget.onAdd,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add, size: 15, color: _kBlueDark),
              SizedBox(width: 2),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _kBlueDark,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _accountRow(BuildContext context, NovelAiAccount account) {
    final isActive = account.id == activeId;
    final trimmedName = _displayName(account).trim();
    final initial = trimmedName.isEmpty
        ? '?'
        : String.fromCharCode(trimmedName.runes.first);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        // 点当前账号行不触发切换/全量刷新（审计 P1-10）；非当前才切换
        onTap: isActive ? null : () => widget.onSwitch(account.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isActive ? _kBlue : _kBlueTint,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  initial,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: isActive ? Colors.white : _kBlueDark,
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 第一行：账号名 + 当前徽章（beta.9 P1-6，不再与删除钮挤一行）
                    Row(children: [
                      Flexible(
                        child: Text(
                          _displayName(account),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            letterSpacing: -0.14,
                            fontWeight:
                                isActive ? FontWeight.w600 : FontWeight.w400,
                            color: _kInk,
                          ),
                        ),
                      ),
                      if (isActive) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: _kBlueTint,
                            borderRadius:
                                BorderRadius.circular(AppRadius.pill),
                          ),
                          child: Text(
                            '当前',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _kBlueDark,
                            ),
                          ),
                        ),
                      ],
                    ]),
                    const SizedBox(height: 1),
                    // 第二行：套餐 · Anlas 全量 · 掩码，额度是关键信息不截断。
                    // 面板模式下当前账号全量信息已在面板头+额度区，不重复（P0-6）
                    if (widget.panelMode && isActive)
                      Text(
                        '当前使用中',
                        style: TextStyle(
                            fontSize: 12, height: 1.35, color: _kGray),
                      )
                    else
                      ValueListenableBuilder<int>(
                      valueListenable:
                          AccountStatusStore.instance.revision,
                      builder: (context, _, __) {
                        final status =
                            AccountStatusStore.instance.of(account.id);
                        final err = status?.error != null &&
                            status?.sub == null;
                        return Text(
                          '${status?.summary ?? '尚未查询'} · ${account.masked}',
                          softWrap: true,
                          style: TextStyle(
                              fontSize: 12,
                              height: 1.35,
                              color: err ? AppColors.red : _kGray),
                        );
                      },
                    ),
                  ],
                ),
              ),
              // ⋯ 菜单：改名 / 重新查询 / 删除（确认弹窗保留）
              _accountMenu(account),
            ],
          ),
        ),
      ),
    );
  }

  Widget _listCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: AppColors.fillSolid,
        borderRadius: BorderRadius.circular(AppRadius.cardXl),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < accounts.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 59,
                color: _kSeparator,
              ),
            _accountRow(context, accounts[i]),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 账户面板模式（P0-6）：无 chip 行；单账号只留添加入口 + ⋯ 菜单，
    // 多账号才出列表卡，列表下方一行添加入口。
    if (widget.panelMode) {
      if (accounts.length <= 1) {
        return Row(children: [
          _addButton(label: '添加账号'),
          const Spacer(),
          if (accounts.isNotEmpty) _accountMenu(accounts.first),
        ]);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _listCard(context),
          const SizedBox(height: 10),
          Align(alignment: Alignment.centerLeft, child: _addButton(label: '添加账号')),
        ],
      );
    }
    // 设置页：原样 chip 行 + 列表卡
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: accounts.isEmpty
                  ? Text(
                      '暂无账号',
                      style: TextStyle(fontSize: 13, color: _kGray),
                    )
                  : DragChips<String>(
                      items: [
                        for (final account in accounts)
                          (account.id, _displayName(account), -1, null),
                      ],
                      // 无当前账号时传空串：不匹配任何项，即无高亮。
                      selected: activeId ?? '',
                      // 点当前 chip 不触发切换回调（P1-10）
                      onChanged: (id) {
                        if (id != activeId) widget.onSwitch(id);
                      },
                    ),
            ),
            const SizedBox(width: 8),
            _addButton(),
          ],
        ),
        if (accounts.isNotEmpty) ...[
          const SizedBox(height: 10),
          _listCard(context),
        ],
      ],
    );
  }
}
