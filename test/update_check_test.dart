import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/update_check.dart';

void main() {
  group('UpdateChecker.isNewer', () {
    test('补丁位更新', () {
      expect(UpdateChecker.isNewer('0.8.57', '0.8.56'), isTrue);
      expect(UpdateChecker.isNewer('0.8.56', '0.8.57'), isFalse);
    });

    test('次版本/主版本更新压过低位', () {
      expect(UpdateChecker.isNewer('0.9.0', '0.8.99'), isTrue);
      expect(UpdateChecker.isNewer('1.0.0', '0.99.99'), isTrue);
      expect(UpdateChecker.isNewer('0.8.99', '0.9.0'), isFalse);
    });

    test('相同版本不是更新', () {
      expect(UpdateChecker.isNewer('0.8.57', '0.8.57'), isFalse);
    });

    test('容忍 v 前缀', () {
      expect(UpdateChecker.isNewer('v0.8.57', '0.8.56'), isTrue);
      expect(UpdateChecker.isNewer('0.8.57', 'v0.8.57'), isFalse);
    });

    test('缺位按 0 处理', () {
      expect(UpdateChecker.isNewer('0.9', '0.8.57'), isTrue);
      expect(UpdateChecker.isNewer('0.8', '0.8.0'), isFalse);
      expect(UpdateChecker.isNewer('0.8.1', '0.8'), isTrue);
    });

    test('两位数段按数值比较而非字符串', () {
      expect(UpdateChecker.isNewer('0.8.10', '0.8.9'), isTrue);
      expect(UpdateChecker.isNewer('0.8.9', '0.8.10'), isFalse);
    });

    test('Beta：同主版本 beta 号数值递增', () {
      expect(UpdateChecker.isNewer('0.9.0-beta.2', '0.9.0-beta.1'), isTrue);
      expect(UpdateChecker.isNewer('0.9.0-beta.1', '0.9.0-beta.2'), isFalse);
      expect(UpdateChecker.isNewer('0.9.0-beta.10', '0.9.0-beta.2'), isTrue);
      expect(UpdateChecker.isNewer('0.9.0-beta.2', '0.9.0-beta.10'), isFalse);
      expect(UpdateChecker.isNewer('0.9.0-beta.1', '0.9.0-beta.1'), isFalse);
    });

    test('Beta：同主版本正式版大于 beta', () {
      expect(UpdateChecker.isNewer('0.9.0', '0.9.0-beta.99'), isTrue);
      expect(UpdateChecker.isNewer('0.9.0-beta.99', '0.9.0'), isFalse);
      expect(UpdateChecker.isNewer('0.9.0-beta.1', '0.9.0'), isFalse);
    });

    test('Beta：主版本优先，0.9.0-beta.1 大于 0.8.76', () {
      expect(UpdateChecker.isNewer('0.9.0-beta.1', '0.8.76'), isTrue);
      expect(UpdateChecker.isNewer('0.8.76', '0.9.0-beta.1'), isFalse);
      expect(UpdateChecker.isNewer('v0.9.0-beta.2', '0.9.0-beta.1'), isTrue);
      // 下一轮 beta 主版本更高时压过上一正式版
      expect(UpdateChecker.isNewer('0.9.1-beta.1', '0.9.0'), isTrue);
    });

    test('构建号 +N 不参与比较', () {
      expect(
          UpdateChecker.isNewer('0.9.0-beta.1+86', '0.9.0-beta.1+85'), isFalse);
      expect(UpdateChecker.isNewer('0.9.0+85', '0.9.0-beta.1+99'), isTrue);
    });
  });

  group('kAppVersion', () {
    test('与 pubspec.yaml 版本一致（不写死，随版本走）', () {
      // CI 注入 --dart-define=APP_VERSION 时 kAppVersion 即注入值；
      // 未注入时为 defaultValue。两种情况都应等于 pubspec 的 x.y.z[-beta.N]
      // （+构建号不进 APP_VERSION）。
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(
              r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)',
              multiLine: true)
          .firstMatch(pubspec);
      expect(match, isNotNull,
          reason: 'pubspec.yaml 应有 version: x.y.z[-beta.N]');
      expect(kAppVersion, match!.group(1));
      expect(kAppVersion, matches(RegExp(r'^\d+\.\d+\.\d+(?:-beta\.\d+)?$')));
    });
  });

  group('ReleaseInfo.apkDigest', () {
    test('默认 null（老 Release 无 digest）', () {
      const info = ReleaseInfo(
        tag: 'v0.8.57',
        version: '0.8.57',
        notes: '',
        apkUrl: 'https://example.invalid/app.apk',
        apkName: 'app.apk',
        apkSize: 1,
      );
      expect(info.apkDigest, isNull);
      expect(info.prerelease, isFalse);
    });

    test('可携带 GitHub asset digest', () {
      const digest =
          'sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
      const info = ReleaseInfo(
        tag: 'v0.8.57',
        version: '0.8.57',
        notes: '',
        apkUrl: 'https://example.invalid/app.apk',
        apkName: 'app.apk',
        apkSize: 1,
        apkDigest: digest,
      );
      expect(info.apkDigest, digest);
    });
  });
}
