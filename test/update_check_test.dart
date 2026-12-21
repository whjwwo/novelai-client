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
  });

  group('kAppVersion', () {
    test('未注入 APP_VERSION 时为 pubspec 同步的默认值', () {
      // CI 用 --dart-define=APP_VERSION=x.y.z 注入时此断言应随版本更新；
      // 本地 flutter test 不带 define，测的是 defaultValue。
      expect(kAppVersion, '0.8.57');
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
