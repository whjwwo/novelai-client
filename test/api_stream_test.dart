import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/api.dart';

Uint8List frame(List<int> body) {
  final out = Uint8List(4 + body.length);
  ByteData.sublistView(out).setUint32(0, body.length, Endian.big);
  out.setRange(4, out.length, body);
  return out;
}

void main() {
  group('GenFrameBuffer 流式帧重组（beta.4 卡生成中修复）', () {
    test('单帧整包到达', () {
      final buf = GenFrameBuffer();
      final frames = buf.add(frame([1, 2, 3]));
      expect(frames.length, 1);
      expect(frames.single, [1, 2, 3]);
      expect(buf.pendingBytes, 0);
    });

    test('帧被任意切分（长度头跨 chunk）仍正确重组', () {
      final buf = GenFrameBuffer();
      final wire = frame(List.generate(100, (i) => i));
      final got = <Uint8List>[];
      // 1 字节、2 字节、7 字节、余下：覆盖长度头与帧体各种切法
      var off = 0;
      for (final n in [1, 2, 7, 3, 50]) {
        got.addAll(buf.add(wire.sublist(off, off + n)));
        off += n;
      }
      expect(got, isEmpty);
      got.addAll(buf.add(wire.sublist(off)));
      expect(got.length, 1);
      expect(got.single, List.generate(100, (i) => i));
      expect(buf.pendingBytes, 0);
    });

    test('一个 chunk 内多帧 + 半帧尾巴', () {
      final buf = GenFrameBuffer();
      final wire = BytesBuilder()
        ..add(frame([9]))
        ..add(frame([8, 8]))
        ..add(frame([7, 7, 7]).sublist(0, 5)); // 第三帧只到一半
      final frames = buf.add(wire.toBytes());
      expect(frames.length, 2);
      expect(frames[0], [9]);
      expect(frames[1], [8, 8]);
      expect(buf.pendingBytes, 5);
      final rest = buf.add(frame([7, 7, 7]).sublist(5));
      expect(rest.single, [7, 7, 7]);
    });

    test('大帧多 chunk 不丢字节', () {
      final buf = GenFrameBuffer();
      final body = List.generate(300000, (i) => i % 251);
      final wire = frame(body);
      final got = <Uint8List>[];
      for (var off = 0; off < wire.length; off += 8192) {
        final end = off + 8192 > wire.length ? wire.length : off + 8192;
        got.addAll(buf.add(wire.sublist(off, end)));
      }
      expect(got.length, 1);
      expect(got.single.length, 300000);
      expect(got.single, body);
    });

    test('异常帧长度抛错而不是无限等待', () {
      final buf = GenFrameBuffer();
      expect(() => buf.add([0xFF, 0xFF, 0xFF, 0xFF]), throwsException);
      final buf2 = GenFrameBuffer();
      expect(() => buf2.add([0, 0, 0, 0]), throwsException);
    });
  });

  group('生成请求超时防卡死（源码审计锁）', () {
    final api = File('lib/api.dart').readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();

    test('连接/响应体/流式空闲都有超时，不再无界等待', () {
      expect(api, contains('connectionTimeout'));
      // zip 响应体空闲超时（旧版 fold 无超时会永远卡）
      expect(api, contains('.timeout(const Duration(seconds: 60))'));
      // 流式空闲 75s（旧版 180s）
      expect(api, contains('resp.timeout(const Duration(seconds: 75))'));
      expect(api, isNot(contains('resp.timeout(const Duration(seconds: 180))')));
    });

    test('流式收到终帧立即结束，不等连接关闭', () {
      expect(api, contains("eventType == 'final'"));
      expect(api, contains('if (sawFinal && finalImage != null) break;'));
    });

    test('取消后旧请求靠会话序号过期，不污染新一轮', () {
      expect(main, contains('_genSession++'));
      expect(main, contains('bool stale() => session != _genSession;'));
      expect(main, contains('if (_batchCancel || stale()) break;'));
    });

    test('用户取消不触发断连降级重试（日志 01:24 取消后又生一张）', () {
      expect(api, contains('_genEpoch++'));
      expect(api, contains("if (cancelled()) throw ApiException('已取消生成');"));
    });

    test('订阅并发查询合并、Toast 双删有 mounted 守卫、504 不漏 HTML', () {
      expect(api, contains('_subInFlight'));
      expect(api, contains('NovelAI 服务暂时不可用'));
      expect(api, contains('HTML 错误页'));
      final theme = File('lib/theme.dart').readAsStringSync();
      expect(theme, contains('if (entry.mounted) entry.remove();'));
    });

    test('30s 响应头前断连自动降级 + 流式熔断（日志 30133ms）', () {
      // idleTimeout 不得再是 30s（与断连耗时吻合）
      expect(api, isNot(contains('idleTimeout = const Duration(seconds: 30)')));
      expect(api, contains('idleTimeout = const Duration(seconds: 300)'));
      // 零帧且未收到响应头才降级，已受理不重试防双扣
      expect(api, contains('frames == 0 && connDropped && !headersReceived'));
      expect(api, contains('_streamPreHeaderDrops >= 2'));
      expect(api, contains('流式响应头到达'));
      expect(api, contains("'Connection', 'close'"));
      expect(api, contains('client.close(force: true)'));
    });

    test('看门狗无进展主动断开', () {
      expect(main, contains('看门狗触发'));
      expect(main, contains('const Duration(seconds: 150)'));
      expect(main, contains('const Duration(seconds: 200)'));
    });
  });
}
