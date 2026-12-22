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

/// 多账号管理单例，持久化在 flutter_secure_storage：
/// - `novelai_accounts`：账号 JSON list；
/// - `novelai_active_account`：当前账号 id（无账号时删除该 key）。
///
/// 首次 [init] 若新 key 不存在而旧版单账号 key `novelai_token` 有值，
/// 迁移为「主账号」并设为当前；旧 key 保留不删（回退旧版仍可用）。
/// 只有新 key 从未写过时才迁移：用户删光账号后写下的是 `[]`，
/// 再次启动不会把旧 token 复活回来。
class AccountManager {
  AccountManager._();

  static final AccountManager instance = AccountManager._();

  factory AccountManager() => instance;

  static const String _accountsKey = 'novelai_accounts';
  static const String _activeKey = 'novelai_active_account';
  static const String _legacyTokenKey = 'novelai_token';

  // 与 main.dart 相同的默认构造，保证能读到旧版写的 novelai_token。
  final FlutterSecureStorage _secure = const FlutterSecureStorage();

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
    final raw = await _secure.read(key: _accountsKey);
    if (raw == null) {
      // 新 key 从未写过：尝试迁移旧版单账号 token。
      final legacy = await _secure.read(key: _legacyTokenKey);
      if (legacy != null && legacy.trim().isNotEmpty) {
        final account = NovelAiAccount(
          id: _newId(),
          name: '主账号',
          token: legacy.trim(),
        );
        _accounts = <NovelAiAccount>[account];
        _activeId = account.id;
        await _persist();
        // 旧 key novelai_token 故意保留，不删除。
      } else {
        _accounts = <NovelAiAccount>[];
        _activeId = null;
      }
    } else {
      _accounts = _decodeAccounts(raw);
      final savedActive = await _secure.read(key: _activeKey);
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

  String _newId() {
    // 时间戳 + 自增计数，并与现有 id 查重，保证唯一。
    var id = '';
    do {
      _idCounter++;
      id = '${DateTime.now().microsecondsSinceEpoch}-$_idCounter';
    } while (_accounts.any((account) => account.id == id));
    return id;
  }

  List<NovelAiAccount> _decodeAccounts(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <NovelAiAccount>[];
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
    } catch (_) {
      // 数据损坏时按无账号处理，不让启动崩掉；下次变更会覆盖写回。
      return <NovelAiAccount>[];
    }
  }

  Future<void> _persist() async {
    await _secure.write(
      key: _accountsKey,
      value: jsonEncode(
        _accounts.map((account) => account.toJson()).toList(),
      ),
    );
    final id = _activeId;
    if (id == null) {
      await _secure.delete(key: _activeKey);
    } else {
      await _secure.write(key: _activeKey, value: id);
    }
  }
}

/// 账号切换区：顶部 [DragChips] 横向点按 / 长按拖动切换，
/// 下方账号列表（名称 + token 掩码 + 当前标记），可添加、可删除。
///
/// 删除先弹内部确认对话框，用户确认后才回调 [onDelete]；
/// 真正的增删切换由调用方接到 [AccountManager] 后重建本组件。
class AccountSwitcher extends StatelessWidget {
  final List<NovelAiAccount> accounts;
  final String? activeId;
  final ValueChanged<String> onSwitch;
  final VoidCallback onAdd;
  final ValueChanged<NovelAiAccount> onDelete;

  const AccountSwitcher({
    super.key,
    required this.accounts,
    required this.activeId,
    required this.onSwitch,
    required this.onAdd,
    required this.onDelete,
  });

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
            '确定删除「${account.name}」（${account.masked}）吗？此操作不可撤销。',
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
    if (confirmed == true) onDelete(account);
  }

  Widget _addButton() {
    return Material(
      color: _kBlueTint,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: InkWell(
        onTap: onAdd,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add, size: 15, color: _kBlueDark),
              SizedBox(width: 2),
              Text(
                '添加',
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
    final trimmedName = account.name.trim();
    final initial = trimmedName.isEmpty
        ? '?'
        : String.fromCharCode(trimmedName.runes.first);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onSwitch(account.id),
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
                          account.name,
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
                    // 第二行：套餐 · Anlas 全量 · 掩码，额度是关键信息不截断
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
              // 删除收进 ⋯ 菜单（确认弹窗保留），不再常驻垃圾桶图标
              PopupMenuButton<String>(
                tooltip: '账号操作',
                icon: Icon(Icons.more_horiz, size: 20, color: _kGray),
                color: AppColors.cardSolid,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md)),
                onSelected: (v) {
                  if (v == 'delete') _confirmDelete(context, account);
                },
                itemBuilder: (_) => [
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Text('删除账号',
                        style: TextStyle(color: AppColors.red)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
                          (account.id, account.name, -1, null), // -1 不显示计数徽章
                      ],
                      // 无当前账号时传空串：不匹配任何项，即无高亮。
                      selected: activeId ?? '',
                      onChanged: onSwitch,
                    ),
            ),
            const SizedBox(width: 8),
            _addButton(),
          ],
        ),
        if (accounts.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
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
          ),
        ],
      ],
    );
  }
}
