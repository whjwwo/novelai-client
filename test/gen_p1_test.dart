import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_client/api.dart';
import 'package:novelai_client/background_gen.dart';
import 'package:novelai_client/gen_logic.dart';
import 'package:novelai_client/refs.dart';
import 'package:novelai_client/upscale_logic.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P1-1/P1-11 冷却口径', () {
    test('429/500/502/503/超时都纳入冷却', () {
      expect(cooldownSecsFor(statusCode: 429), 30);
      expect(cooldownSecsFor(statusCode: 500), 20);
      expect(cooldownSecsFor(statusCode: 502), 20);
      expect(cooldownSecsFor(statusCode: 503), 20);
      expect(cooldownSecsFor(uncertain: true), 30);
      expect(cooldownSecsFor(statusCode: 400), 0);
      expect(cooldownSecsFor(statusCode: 401), 0);
    });
    test('504 基础 30s，连续递增封顶 90s', () {
      expect(cooldownSecsFor(statusCode: 504, consecutive504: 1), 30);
      expect(cooldownSecsFor(statusCode: 504, consecutive504: 2), 45);
      expect(cooldownSecsFor(statusCode: 504, consecutive504: 3), 60);
      expect(cooldownSecsFor(statusCode: 504, consecutive504: 99), 90);
    });
    test('504 文案不写死秒数，与倒计时对齐', () {
      final api = File('lib/api.dart').readAsStringSync();
      expect(api, isNot(contains('等 30–60 秒再重试')));
      expect(api, contains('等错误条冷却倒计时结束再重试'));
    });
    test('冷却下沉生成入口，关错误条不清冷却', () {
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains('冷却下沉入口统一拦截'));
      expect(main, contains('关错误条不清冷却'));
      // 关闭错误条处不再清零（全文件只剩 _startRetryCooldown 内部归零）
      final closeIdx = main.indexOf('关闭生成错误条');
      final closeBlock = main.substring(closeIdx, closeIdx + 400);
      expect(closeBlock, isNot(contains('_retryCooldownN.value = 0')));
    });
  });

  group('P1-10 额度判定', () {
    bool q(double usage, double purchased,
            {bool active = true,
            int w = 832,
            int h = 1216,
            int steps = 23,
            bool img2img = false,
            bool v5 = true}) =>
        inQuotaFor(
          isV5: v5,
          subActive: active,
          usagePercent: usage,
          purchasedPercent: purchased,
          width: w,
          height: h,
          steps: steps,
          hasImg2img: img2img,
        );
    test('剩 0.01% 不足单张 0.06% 不算额度内', () {
      expect(q(0.01, 0), isFalse);
      expect(q(0.05, 0), isFalse);
      expect(q(0.06, 0), isTrue);
      expect(q(0.03, 0.03), isTrue);
    });
    test('订阅无效/非V5/超步数/超像素/图生图都不算额度内', () {
      expect(q(100, 0, active: false), isFalse);
      expect(q(100, 0, v5: false), isFalse);
      expect(q(100, 0, steps: 29), isFalse);
      expect(q(100, 0, w: 1664, h: 2432), isFalse);
      expect(q(100, 0, img2img: true), isFalse);
    });
    test('大尺寸单张消耗更高，门槛随之抬高', () {
      // 1024×1024·28步 ≈0.0757%
      expect(q(0.07, 0, w: 1024, h: 1024, steps: 28), isFalse);
      expect(q(0.08, 0, w: 1024, h: 1024, steps: 28), isTrue);
    });
  });

  group('P1-5 精确参考硬截断', () {
    List<PreciseRef> refs(int n,
            {String type = 'character', double strength = 1}) =>
        [
          for (var i = 0; i < n; i++)
            PreciseRef(path: '/tmp/r$i.png', type: type, strength: strength)
        ];
    test('V5 上限 8、V4.5 上限 4', () {
      expect(truncatePreciseRefs(refs(10), true).kept.length, 8);
      expect(truncatePreciseRefs(refs(10), true).droppedOverLimit, 2);
      expect(truncatePreciseRefs(refs(8), false).kept.length, 4);
      expect(truncatePreciseRefs(refs(8), false).droppedOverLimit, 4);
    });
    test('V4.5 服装参考剔除不静默改角色，停用项不占名额', () {
      final list = [
        PreciseRef(path: '/tmp/a.png', type: 'costume'),
        ...refs(4),
        PreciseRef(path: '/tmp/off.png', enabled: false),
      ];
      final t = truncatePreciseRefs(list, false);
      expect(t.kept.length, 4);
      expect(t.droppedCostume, 1);
      expect(t.kept.any((r) => r.type == 'costume'), isFalse);
    });
    test('强度钳制计数回告', () {
      expect(
          truncatePreciseRefs(refs(2, strength: 5), false).strengthClamped, 2);
      expect(
          truncatePreciseRefs(refs(2, strength: 5), true).strengthClamped, 0);
    });
    test('探索/AI/切模型入口共用上限校验（源码锁）', () {
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains('探索入口共用上限校验'));
      expect(main, contains('AI 入口共用上限校验'));
      expect(main, contains('_applyModelRefLimits'));
      expect(main, contains('超 V4.5 上限'));
    });
  });

  group('P1-2 重绘尺寸与费用', () {
    test('限内尺寸原样保留', () {
      expect(inpaintTargetSize(832, 1216), (832, 1216));
      expect(inpaintTargetSize(1024, 1024), (1024, 1024));
    });
    test('超分大图统一缩到额度像素内且 64 倍数', () {
      final (w, h) = inpaintTargetSize(1664, 2432);
      expect(w * h, lessThanOrEqualTo(1100000));
      expect(w % 64, 0);
      expect(h % 64, 0);
      expect(w, 832);
      expect(h, 1216);
    });
    test('费用随尺寸/步数缩放，不固定 18', () {
      expect(inpaintCostAnlas(832, 1216, 23), 18);
      expect(inpaintCostAnlas(512, 512, 23), lessThan(18));
      expect(inpaintCostAnlas(832, 1216, 46), 36);
    });
    test('重绘页有取消与冷却，失败走扣费说明（源码锁）', () {
      final page = File('lib/inpaint.dart').readAsStringSync();
      final main = File('lib/main.dart').readAsStringSync();
      expect(page, contains('取消生成'));
      expect(page, contains('cooldownListenable'));
      expect(main, contains('_cancelInpaint'));
      expect(main, contains('失败与主页一致语义'));
    });
  });

  group('P1-4 批量费用护栏', () {
    test('额度跨界点明示', () {
      final plan = planBatch(
        batch: 8,
        quotaEligible: true,
        subActive: true,
        quotaPercentLeft: 0.18, // 够 3 张
        perImagePercent: 0.06,
        baseAnlasPerImage: 18,
        refAnlasPerImage: 0,
      );
      expect(plan.quotaImages, 3);
      expect(plan.anlasImages, 5);
      expect(plan.anlasCost, 90);
      expect(plan.crossesQuota, isTrue);
    });
    test('精确参考费每张都算，额度内也不免', () {
      final plan = planBatch(
        batch: 4,
        quotaEligible: true,
        subActive: true,
        quotaPercentLeft: 100,
        perImagePercent: 0.06,
        baseAnlasPerImage: 18,
        refAnlasPerImage: 10,
      );
      expect(plan.quotaImages, 4);
      expect(plan.anlasCost, 40);
    });
    test('订阅无效额度张数为 0', () {
      final plan = planBatch(
        batch: 2,
        quotaEligible: true,
        subActive: false,
        quotaPercentLeft: 100,
        perImagePercent: 0.06,
        baseAnlasPerImage: 18,
        refAnlasPerImage: 0,
      );
      expect(plan.quotaImages, 0);
      expect(plan.anlasCost, 36);
    });
    test('每张前复查+暂停询问+忙碌明示（源码锁）', () {
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains('每张前费用复查'));
      expect(main, contains('V5 额度已用完'));
      expect(main, contains('生成中，已忽略本次点击'));
      expect(main, contains('_aiQuotaAvailableFor'));
    });
  });

  group('P1-3 参数快照', () {
    test('快照深拷贝参考配置，改原对象不漂移', () {
      final r = PreciseRef(path: '/tmp/a.png', strength: 1);
      final copy = r.copy();
      r.strength = 5;
      r.enabled = false;
      expect(copy.strength, 1);
      expect(copy.enabled, isTrue);
      final img = Img2ImgConfig(path: '/tmp/b.png', strength: 0.5);
      final imgCopy = img.copy();
      img.strength = 0.9;
      expect(imgCopy.strength, 0.5);
    });
    test('整批与重试共用快照（源码锁）', () {
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains('_captureGenSnapshot'));
      expect(main, contains('snapshot: err.snapshot'));
      expect(main, contains('model: snap.model.id'));
      expect(main, contains('accountId: snap.accountId'));
    });
  });

  group('P1-6 参考图预检/缩放/缓存', () {
    test('文件缺失定位到具体哪张且未发送未扣费', () async {
      final api = NovelAiApi();
      await expectLater(
        api.generate(
          token: 'dummy',
          model: 'nai-diffusion-5-full',
          prompt: '1girl',
          negativePrompt: '',
          width: 832,
          height: 1216,
          steps: 23,
          scale: 5,
          sampler: 'k_euler_ancestral',
          seed: 1,
          qualityTags: 'off',
          preciseRefs: [
            PreciseRef(path: '/tmp/definitely-missing-ref-xyz.png')
          ],
        ),
        throwsA(isA<ApiException>()
            .having((e) => e.notSent, 'notSent', isTrue)
            .having((e) => e.message, 'message', contains('精确参考第 1 张'))),
      );
    });
    test('notSent 扣费说明明确未扣费', () {
      expect(chargeNoteForError(const ApiException('x', notSent: true)),
          contains('未扣费'));
    });
    test('入选缩放副本+批量编码缓存（源码锁）', () {
      final main = File('lib/main.dart').readAsStringSync();
      final api = File('lib/api.dart').readAsStringSync();
      expect(main, contains('_scaledRefCopy'));
      expect(main, contains('_precheckRefFiles'));
      expect(api, contains('_encodedCache'));
      expect(api, contains('_encodeLocalImage'));
    });
  });

  group('P1-7 超分统一锁', () {
    test('后到者拿不到锁，释放后可再抢', () {
      final lock = UpscaleTaskLock.instance;
      final a = lock.acquire('手动超分');
      expect(a, isNotNull);
      expect(lock.acquire('自动超分'), isNull);
      expect(lock.owner, '手动超分');
      lock.release(a);
      final b = lock.acquire('自动超分');
      expect(b, isNotNull);
      lock.release(b);
      expect(lock.busy, isFalse);
    });
    test('释放别人的令牌无副作用，取消只认自己', () {
      final lock = UpscaleTaskLock.instance;
      final a = lock.acquire('自动超分');
      lock.release(999999);
      expect(lock.busy, isTrue);
      expect(lock.isOwner(a), isTrue);
      expect(lock.isOwner(999999), isFalse);
      lock.release(a);
    });
    test('手动/自动共用锁且有整体超时（源码锁）', () {
      final up = File('lib/upscale.dart').readAsStringSync();
      final main = File('lib/main.dart').readAsStringSync();
      expect(up, contains("acquire('手动超分')"));
      expect(main, contains("acquire('自动超分')"));
      expect(up, contains('kUpscaleTimeout'));
      expect(main, contains('kUpscaleTimeout'));
    });
  });

  group('P1-8 前台服务句柄配平', () {
    const channel = MethodChannel('novelai_client/background');
    var startCalls = 0;
    var stopCalls = 0;
    var startOk = true;

    setUp(() {
      startCalls = 0;
      stopCalls = 0;
      startOk = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'startService':
            startCalls++;
            return startOk;
          case 'stopService':
            stopCalls++;
            return true;
          default:
            return true;
        }
      });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('两持有者先还一个不停服务，最后一个才停', () async {
      final a = await BackgroundGen.start('生成', 'x');
      final b = await BackgroundGen.start('超分', 'y');
      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(startCalls, 1); // 已运行只更新通知不重复启动
      await BackgroundGen.stop(a);
      expect(stopCalls, 0);
      expect(BackgroundGen.running, isTrue);
      await BackgroundGen.stop(b);
      expect(stopCalls, 1);
      expect(BackgroundGen.running, isFalse);
    });

    test('null 句柄与陌生句柄 stop 不误停他人', () async {
      final a = await BackgroundGen.start('生成', 'x');
      await BackgroundGen.stop(null); // 后台开关关的那轮
      await BackgroundGen.stop(const BackgroundGenHandle(999999));
      expect(stopCalls, 0);
      expect(BackgroundGen.running, isTrue);
      await BackgroundGen.stop(a);
      expect(stopCalls, 1);
    });

    test('start 失败返回 null 且不残留持有者', () async {
      startOk = false;
      final a = await BackgroundGen.start('生成', 'x');
      expect(a, isNull);
      expect(BackgroundGen.running, isFalse);
      startOk = true;
      final b = await BackgroundGen.start('生成', 'x');
      expect(b, isNotNull);
      await BackgroundGen.stop(b);
      expect(stopCalls, 1);
    });
  });

  group('P1-9 账户刷新与过期标记', () {
    test('回前台>60s 刷新、开面板刷新、过期标记（源码锁）', () {
      final main = File('lib/main.dart').readAsStringSync();
      expect(main, contains('距上次查询 >60s 自动刷新'));
      expect(main, contains('打开面板触发一次刷新'));
      expect(main, contains("_badge('数据过期'"));
      expect(main, contains('刷新失败，显示的是旧数据'));
    });
  });

  group('P1-11 熔断半开与站点隔离', () {
    test('连续 2 次断连熔断，10 分钟后半开放行', () {
      final breaker = StreamCircuitBreaker();
      final t0 = DateTime(2027, 1, 3, 0, 0);
      expect(breaker.allowsStream('site-a', t0), isTrue);
      breaker.recordDrop('site-a', t0);
      expect(breaker.allowsStream('site-a', t0), isTrue);
      breaker.recordDrop('site-a', t0);
      expect(breaker.allowsStream('site-a', t0), isFalse);
      expect(breaker.allowsStream('site-a', t0.add(const Duration(minutes: 9))),
          isFalse);
      expect(
          breaker.allowsStream('site-a', t0.add(const Duration(minutes: 10))),
          isTrue);
    });
    test('按站点隔离，成功清零，探活再断重新计时', () {
      final breaker = StreamCircuitBreaker();
      final t0 = DateTime(2027, 1, 3, 0, 0);
      breaker.recordDrop('site-a', t0);
      breaker.recordDrop('site-a', t0);
      expect(breaker.allowsStream('site-b', t0), isTrue);
      final t1 = t0.add(const Duration(minutes: 10));
      breaker.recordDrop('site-a', t1); // 探活失败
      expect(breaker.allowsStream('site-a', t1), isFalse);
      expect(
          breaker.allowsStream('site-a', t1.add(const Duration(minutes: 10))),
          isTrue);
      breaker.recordSuccess('site-a');
      expect(breaker.dropsFor('site-a'), 0);
      expect(breaker.allowsStream('site-a', t1), isTrue);
    });
    test('api 按站点熔断+V5 连续 504 计数（源码锁）', () {
      final api = File('lib/api.dart').readAsStringSync();
      expect(api, contains('StreamCircuitBreaker'));
      expect(api, contains('10 分钟后自动探活一次流式'));
      expect(api, contains('note504'));
    });
  });
}
