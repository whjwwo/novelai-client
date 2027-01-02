import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/accounts.dart';
import 'package:novelai_client/app_log.dart';
import 'package:novelai_client/base_url_guard.dart';
import 'package:novelai_client/log_mask.dart';
import 'package:novelai_client/metadata_guard.dart';
import 'package:novelai_client/update_check.dart';
import 'package:novelai_client/update_logic.dart';

class _MemKv implements SecureKv {
  final Map<String, String> map = {};
  @override
  Future<String?> read(String key) async => map[key];
  @override
  Future<void> write(String key, String value) async => map[key] = value;
  @override
  Future<void> delete(String key) async => map.remove(key);
}

void main() {
  group('maskSecrets 结构化脱敏（P1-2）', () {
    test('Bearer 只留尾 4 位', () {
      final out = maskSecrets('Authorization: Bearer abcdef123456');
      expect(out, contains('Bearer ••••3456'));
      expect(out, isNot(contains('abcdef')));
    });
    test('api_key 短值也掩（URL query 形态）', () {
      final out = maskSecrets('GET https://x.test/?api_key=short1&page=2');
      expect(out, isNot(contains('short1')));
      expect(out, contains('page=2'));
    });
    test('password / token 键值掩码', () {
      expect(maskSecrets('password=hunter2'), isNot(contains('hunter2')));
      expect(maskSecrets('token: abc12345'), isNot(contains('abc12345')));
      expect(maskSecrets('"secret": "s3cr3t-value"'),
          isNot(contains('s3cr3t')));
    });
    test('URL userinfo 剥除', () {
      final out = maskSecrets('https://user:p4ssw0rd@host.test/path');
      expect(out, isNot(contains('p4ssw0rd')));
      expect(out, isNot(contains('user:')));
      expect(out, contains('host.test'));
    });
    test('sk- 前缀与点分 JWT', () {
      expect(maskSecrets('key sk-proj-abcdefgh12345678'),
          isNot(contains('abcdefgh')));
      const jwt =
          'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signaturepart123';
      final out = maskSecrets('jwt=$jwt');
      expect(out, isNot(contains('eyJhbGci')));
      expect(out, isNot(contains('signaturepart')));
    });
    test('长串兜底 + 普通文本不动', () {
      expect(maskSecrets('token abcdefghijklmnopqrstuvwx'),
          isNot(contains('abcdefghijklmnopqrst')));
      expect(maskSecrets('生成完成 832x1216 用时 12s'), '生成完成 832x1216 用时 12s');
    });
  });

  group('checkBaseUrl（P1-1）', () {
    test('https 通过并剥 userinfo/query/fragment', () {
      final c = checkBaseUrl('https://user:pass@api.test:8443/v1/?token=x#y');
      expect(c.ok, isTrue);
      expect(c.sanitized, 'https://api.test:8443/v1');
      expect(c.needsInsecureConfirm, isFalse);
    });
    test('无 scheme 补 https', () {
      expect(checkBaseUrl('api.test/v1').sanitized, 'https://api.test/v1');
    });
    test('公网 http 拒绝', () {
      final c = checkBaseUrl('http://api.test/v1');
      expect(c.ok, isFalse);
      expect(c.error, contains('https'));
      expect(c.hostForLog, 'api.test');
    });
    test('局域网/localhost http 放行但需二次确认', () {
      for (final u in [
        'http://localhost:11434/v1',
        'http://127.0.0.1:8080',
        'http://192.168.1.5:3000/v1',
        'http://10.0.0.2/v1',
        'http://172.16.0.9/v1',
        'http://my-pc.local:8080',
      ]) {
        final c = checkBaseUrl(u);
        expect(c.ok, isTrue, reason: u);
        expect(c.needsInsecureConfirm, isTrue, reason: u);
      }
      expect(checkBaseUrl('http://172.32.0.1/v1').ok, isFalse);
      expect(checkBaseUrl('http://8.8.8.8/v1').ok, isFalse);
    });
    test('非法 scheme/空拒绝，sanitizeOrEmpty 清空', () {
      expect(checkBaseUrl('ftp://api.test').ok, isFalse);
      expect(checkBaseUrl('').ok, isFalse);
      expect(sanitizeBaseUrlOrEmpty('http://evil.test/?k=1'), '');
      expect(sanitizeBaseUrlOrEmpty('https://a.test/?k=1'), 'https://a.test');
    });
  });

  group('账号迁移/删除（P1-3/P1-7）', () {
    test('legacy token 迁移为主账号', () async {
      final kv = _MemKv()..map[AccountManager.legacyTokenKey] = 'tok-legacy-1234';
      final mgr = AccountManager.forTest(kv);
      await mgr.init();
      expect(mgr.accounts.length, 1);
      expect(mgr.active?.name, '主账号');
      expect(kv.map[AccountManager.accountsKey], contains('tok-legacy-1234'));
    });
    test('删光账号一并删 legacy，不复活', () async {
      final kv = _MemKv()..map[AccountManager.legacyTokenKey] = 'tok-legacy-1234';
      final mgr = AccountManager.forTest(kv);
      await mgr.init();
      await mgr.remove(mgr.accounts.first.id);
      expect(mgr.accounts, isEmpty);
      expect(kv.map.containsKey(AccountManager.legacyTokenKey), isFalse);
      expect(kv.map[AccountManager.accountsKey], '[]');
      final mgr2 = AccountManager.forTest(kv);
      await mgr2.init();
      expect(mgr2.accounts, isEmpty);
    });
    test('损坏账号数据按空处理不崩', () {
      expect(AccountManager.decodeAccounts('not-json'), isEmpty);
      expect(AccountManager.decodeAccounts('{"a":1}'), isEmpty);
      expect(
          AccountManager.decodeAccounts(
              '[{"id":"1","name":"a","token":"t"},{"id":"1","name":"b","token":"u"},{"id":"","name":"c","token":"v"}]'),
          hasLength(1));
    });
    test('masked/toString 不露原文', () {
      const a = NovelAiAccount(id: '1', name: 'a', token: 'secret-token-9999');
      expect(a.masked, '••••9999');
      expect(a.toString(), isNot(contains('secret-token')));
    });
  });

  group('更新下载校验（P1-11）', () {
    ReleaseInfo info({
      String url =
          'https://github.com/whjwwo/novelai-client/releases/download/v1/app.apk',
      String name = 'app.apk',
      int size = 50 * 1024 * 1024,
      String? digest =
          'sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    }) =>
        ReleaseInfo(
            tag: 'v1',
            version: '1',
            notes: '',
            apkUrl: url,
            apkName: name,
            apkSize: size,
            apkDigest: digest);
    test('合规附件通过', () {
      expect(UpdateChecker.validateReleaseInfo(info()), isNull);
    });
    test('无 digest 强制拒绝', () {
      expect(UpdateChecker.validateReleaseInfo(info(digest: null)),
          contains('digest'));
      expect(UpdateChecker.validateReleaseInfo(info(digest: 'md5:abc')),
          contains('digest'));
    });
    test('host 白名单外/http 拒绝', () {
      expect(
          UpdateChecker.validateReleaseInfo(
              info(url: 'https://evil.test/app.apk')),
          contains('host'));
      expect(
          UpdateChecker.validateReleaseInfo(info(
              url: 'http://github.com/whjwwo/novelai-client/app.apk')),
          contains('host'));
    });
    test('路径穿越文件名拒绝', () {
      expect(UpdateChecker.validateReleaseInfo(info(name: '../app.apk')),
          contains('文件名'));
      expect(UpdateChecker.validateReleaseInfo(info(name: 'a/b.apk')),
          contains('文件名'));
      expect(isSafeApkName('app-release.apk'), isTrue);
    });
    test('大小异常与上限', () {
      expect(UpdateChecker.validateReleaseInfo(info(size: 0)), contains('大小'));
      expect(
          UpdateChecker.validateReleaseInfo(info(size: kMaxApkBytes + 1)),
          contains('大小'));
      expect(downloadByteCap(1234), 1234);
      expect(downloadByteCap(0), kMaxApkBytes);
    });
  });

  group('日志转义/重读（P1-12）', () {
    test('换行堆栈转义后可逆重读', () {
      const msg = '失败\n#0 frame\n#1 frame \\ path';
      final entry = LogEntry(DateTime(2027, 1, 3, 1, 2, 3), 'ERROR', '生成', msg);
      final parsed = AppLog.parseLine(entry.fileLine);
      expect(parsed, isNotNull);
      expect(parsed!.message, msg);
      expect(entry.fileLine.contains('\n'), isFalse);
    });
    test('旧格式行仍可解析', () {
      final parsed =
          AppLog.parseLine('2027-01-03 01:02:03 [INFO] [账户] 已加载 1 个账号');
      expect(parsed?.tag, '账户');
    });
  });

  group('metadata 擦除判定（P1-7）', () {
    // 1x1 透明 PNG
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=');
    test('干净 PNG 通过，非 PNG 判残留', () async {
      final dir = await Directory.systemTemp.createTemp('meta-test');
      addTearDown(() => dir.delete(recursive: true));
      final clean = File('${dir.path}/clean.png');
      await clean.writeAsBytes(png);
      final ok = await MetadataGuard.enforce(
          path: clean.path,
          customEnabled: false,
          customPositive: '',
          customNegative: '');
      expect(ok.passed, isTrue);
      final bad = File('${dir.path}/bad.png');
      await bad.writeAsString('not a png');
      final no = await MetadataGuard.enforce(
          path: bad.path,
          customEnabled: false,
          customPositive: '',
          customNegative: '');
      expect(no.passed, isFalse);
    });
    test('tEXt 残留被自动剔除并复检通过', () async {
      final dir = await Directory.systemTemp.createTemp('meta-test2');
      addTearDown(() => dir.delete(recursive: true));
      final bytes = _insertTextChunk(png, 'Description', 'secret prompt');
      final f = File('${dir.path}/dirty.png');
      await f.writeAsBytes(bytes);
      final before = await MetadataGuard.readDisplay(f.path);
      expect(before?.hasMeta, isTrue);
      final r = await MetadataGuard.enforce(
          path: f.path,
          customEnabled: false,
          customPositive: '',
          customNegative: '');
      expect(r.passed, isTrue);
      final after = await MetadataGuard.readDisplay(f.path);
      expect(after?.hasMeta, isFalse);
    });
  });
}

/// 在 IHDR 后插入一个 tEXt 块（带正确 CRC）。
Uint8List _insertTextChunk(Uint8List png, String keyword, String value) {
  final data = <int>[...latin1.encode(keyword), 0, ...utf8.encode(value)];
  final type = latin1.encode('tEXt');
  final chunk = BytesBuilder()
    ..add(_be32(data.length))
    ..add(type)
    ..add(data)
    ..add(_be32(_crc32(<int>[...type, ...data])));
  // PNG 签名 8 + IHDR 块 25 = 33
  return Uint8List.fromList(
      <int>[...png.sublist(0, 33), ...chunk.toBytes(), ...png.sublist(33)]);
}

List<int> _be32(int v) =>
    <int>[(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}
