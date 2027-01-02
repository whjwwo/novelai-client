import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// 水苍玉看板娘：精美水彩插画版定稿素材（assets/mascot/，CI 由 mascot-blobs 还原）。
/// Q 版小人常驻主页右下，状态随生成进程切换，气泡克制出现不刷屏。
enum MascotMood { idle, generating, done, upscale, fail, night }

extension MascotMoodAssets on MascotMood {
  String get asset => switch (this) {
        MascotMood.idle => 'assets/mascot/chibi_idle.webp',
        MascotMood.generating => 'assets/mascot/chibi_generating.webp',
        MascotMood.done => 'assets/mascot/chibi_done.webp',
        MascotMood.upscale => 'assets/mascot/chibi_upscale.webp',
        MascotMood.fail => 'assets/mascot/chibi_fail.webp',
        MascotMood.night => 'assets/mascot/chibi_night.webp',
      };

  String get bubble => switch (this) {
        MascotMood.idle => '今天想画什么？',
        MascotMood.generating => '灵感正在凝聚…',
        MascotMood.done => '画好啦！',
        MascotMood.upscale => '正在打磨细节…',
        MascotMood.fail => '没关系，再试一次',
        MascotMood.night => '夜深了，早点休息',
      };
}

/// 闲时小动作：呼吸 / 左右摆 / 看向你 / 伸懒腰 / 擦玉璧玩水滴 / 托腮发呆。
/// 素材复用六状态裁切，靠变换组合区分，不新增图片。
enum _IdleAct { breathe, sway, look, stretch, droplet, daydream }

extension on _IdleAct {
  String get asset => switch (this) {
        _IdleAct.stretch => MascotMood.done.asset,
        _IdleAct.droplet => MascotMood.upscale.asset,
        _IdleAct.daydream => MascotMood.generating.asset,
        _ => MascotMood.idle.asset,
      };
  String? get line => switch (this) {
        _IdleAct.stretch => '伸个懒腰～',
        _IdleAct.droplet => '擦擦玉璧，水光更好',
        _IdleAct.daydream => '在想下一幅画…',
        _IdleAct.look => '嗯？看着我做什么',
        _ => null,
      };
}

const List<String> _idleLines = [
  '今天想画什么？',
  '以水为墨，以玉为心',
  '灵感正等着与你相遇',
  '慢慢来，画面会自己浮现',
  '要不要试试随机刷图找灵感？',
  '固定标签和画师测试都备好了',
  '水面很平静，适合画一张',
];

const List<String> _tapLines = [
  '嗯？',
  '被你发现啦',
  '玉璧亮不亮？',
  '陪你画画最开心了',
  '再点一下试试？',
];

/// 对话专属人物动作：每句台词配一个专属动作/表情，
/// 素材切换 + 变换组合，换对话就换动作，不再一直同一个动作。
enum _SpeechAct {
  invite, // 今天想画什么：前倾探身邀请
  motto, // 以水为墨：缓摆如水纹
  encounter, // 灵感相遇：挥手素材小跳
  floatUp, // 画面浮现：托腮缓缓上浮
  shuffle, // 随机刷图：转一圈
  ready, // 都备好了：擦玉璧点头
  calm, // 水面平静：沉静慢呼吸下沉
  stretch, // 伸懒腰
  polish, // 擦玉璧
  daydream, // 托腮发呆
  look, // 看向你：探头
  curious, // 嗯？歪头
  found, // 被发现：弹跳
  sparkle, // 玉璧亮不亮：擦玉璧闪烁点头
  happy, // 最开心：挥手摇摆
  again, // 再点一下：探身眨眼式前倾
  spin, // 转圈
  wave, // 嗨：挥手
  shy, // 好痒：害羞缩躲
  hide, // 躲起来：缩得更小
  generating, // 凝聚中：托腮微晃
  done, // 画好啦：举手庆祝跳
  upscale, // 打磨细节：擦拭点头
  comfort, // 没关系：轻拍安慰
  yawn, // 夜深了：打哈欠下沉
}

extension on _SpeechAct {
  String get asset => switch (this) {
        _SpeechAct.encounter ||
        _SpeechAct.shuffle ||
        _SpeechAct.happy ||
        _SpeechAct.again ||
        _SpeechAct.wave ||
        _SpeechAct.done ||
        _SpeechAct.stretch =>
          MascotMood.done.asset,
        _SpeechAct.floatUp ||
        _SpeechAct.daydream ||
        _SpeechAct.generating =>
          MascotMood.generating.asset,
        _SpeechAct.ready ||
        _SpeechAct.polish ||
        _SpeechAct.sparkle ||
        _SpeechAct.upscale =>
          MascotMood.upscale.asset,
        _SpeechAct.shy ||
        _SpeechAct.hide ||
        _SpeechAct.comfort =>
          MascotMood.fail.asset,
        _SpeechAct.yawn => MascotMood.night.asset,
        _ => MascotMood.idle.asset,
      };
}

/// 台词 → 专属动作映射（闲时/点击/状态逐句配齐）。
_SpeechAct _actForLine(String line) => switch (line) {
      '今天想画什么？' => _SpeechAct.invite,
      '以水为墨，以玉为心' => _SpeechAct.motto,
      '灵感正等着与你相遇' => _SpeechAct.encounter,
      '慢慢来，画面会自己浮现' => _SpeechAct.floatUp,
      '要不要试试随机刷图找灵感？' => _SpeechAct.shuffle,
      '固定标签和画师测试都备好了' => _SpeechAct.ready,
      '水面很平静，适合画一张' => _SpeechAct.calm,
      '伸个懒腰～' => _SpeechAct.stretch,
      '擦擦玉璧，水光更好' => _SpeechAct.polish,
      '在想下一幅画…' => _SpeechAct.daydream,
      '嗯？看着我做什么' => _SpeechAct.look,
      '嗯？' => _SpeechAct.curious,
      '被你发现啦' => _SpeechAct.found,
      '玉璧亮不亮？' => _SpeechAct.sparkle,
      '陪你画画最开心了' => _SpeechAct.happy,
      '再点一下试试？' => _SpeechAct.again,
      '转个圈给你看' => _SpeechAct.spin,
      '嗨～' => _SpeechAct.wave,
      '玉璧擦亮啦' => _SpeechAct.polish,
      '好痒，别戳啦' => _SpeechAct.shy,
      '别戳啦，我躲起来了…' => _SpeechAct.hide,
      '灵感正在凝聚…' => _SpeechAct.generating,
      '画好啦！' => _SpeechAct.done,
      '正在打磨细节…' => _SpeechAct.upscale,
      '没关系，再试一次' => _SpeechAct.comfort,
      '夜深了，早点休息' => _SpeechAct.yawn,
      _ => _SpeechAct.invite,
    };

/// 主页右下 Q 版陪伴小人：
/// - 闲时小动作自动轮换（呼吸/摆动/看向/伸懒腰/擦玉璧/托腮），不单一；
/// - 气泡短暂出现后必消失，台词轮换不重复，深夜提醒只偶尔出现；
/// - 点按随机互动（弹跳/转圈/挥手/害羞/擦玉璧），连点反应升级。
/// 动画只动 Transform/Opacity 并 RepaintBoundary 隔离，不重建主页。
class MascotCompanion extends StatefulWidget {
  final MascotMood mood;
  const MascotCompanion({super.key, required this.mood});

  @override
  State<MascotCompanion> createState() => _MascotCompanionState();
}

class _MascotCompanionState extends State<MascotCompanion>
    with TickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);
  // 点按互动动画（弹跳/转圈/害羞缩放共用一条曲线驱动）
  late final AnimationController _tapAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  );
  // 对话专属动作动画：每句台词触发一次，动作与台词一一对应
  late final AnimationController _speechAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  final Random _random = Random();

  String? _bubble;
  bool _bubbleLeaving = false;
  int _bubbleSeq = 0;
  Timer? _bubbleTimer;
  Timer? _bubbleClearTimer;
  Timer? _idleTimer;
  Timer? _actTimer;
  Timer? _tapAssetTimer;

  _IdleAct _act = _IdleAct.breathe;
  _SpeechAct? _speechAct; // 当前台词的专属动作（气泡在场期间生效）
  String? _tapAsset; // 点按互动临时素材（挥手/擦玉璧），到时还原
  int _tapKind = 0; // 0 弹跳 1 转圈 2 挥手 3 害羞 4 擦玉璧
  int _tapStreak = 0;
  DateTime? _lastTapAt;
  String? _lastLine;
  int _nightBubbleCount = 0;

  bool get _isIdle =>
      widget.mood == MascotMood.idle || widget.mood == MascotMood.night;

  @override
  void initState() {
    super.initState();
    // 开场只轻轻说一句闲话，深夜也不一上来就催睡
    _showBubble(_nextIdleLine(), const Duration(milliseconds: 2400));
    _scheduleIdleBubble();
    _scheduleAct();
  }

  @override
  void didUpdateWidget(MascotCompanion old) {
    super.didUpdateWidget(old);
    if (old.mood != widget.mood) {
      final hold = switch (widget.mood) {
        MascotMood.done ||
        MascotMood.fail =>
          const Duration(milliseconds: 2600),
        MascotMood.generating ||
        MascotMood.upscale =>
          const Duration(milliseconds: 2600),
        // 回到闲时/深夜不立刻说话，避免「夜深了」常驻感
        _ => Duration.zero,
      };
      if (hold > Duration.zero) {
        _showBubble(widget.mood.bubble, hold);
      } else {
        _hideBubble();
      }
      _scheduleAct();
    }
  }

  String _nextIdleLine() {
    var line = _idleLines[_random.nextInt(_idleLines.length)];
    if (line == _lastLine) {
      line = _idleLines[(_idleLines.indexOf(line) + 1) % _idleLines.length];
    }
    _lastLine = line;
    return line;
  }

  void _scheduleIdleBubble() {
    _idleTimer?.cancel();
    // 闲时 45–75 秒随机说一句，停留 2.4 秒必消失，不刷屏不遮图
    final gap = 45 + _random.nextInt(31);
    _idleTimer = Timer(Duration(seconds: gap), () {
      if (!mounted) return;
      if (_isIdle && _bubble == null) {
        if (widget.mood == MascotMood.night) {
          _nightBubbleCount++;
          // 深夜提醒每 4 次闲话才出现一次，其余轮换普通台词
          _showBubble(
              _nightBubbleCount % 4 == 0
                  ? MascotMood.night.bubble
                  : _nextIdleLine(),
              const Duration(milliseconds: 2400));
        } else {
          _showBubble(_nextIdleLine(), const Duration(milliseconds: 2400));
        }
      }
      _scheduleIdleBubble();
    });
  }

  /// 闲时小动作轮换：每 6–10 秒换一个，不与上一个重复。
  void _scheduleAct() {
    _actTimer?.cancel();
    if (!_isIdle) return;
    final gap = 6 + _random.nextInt(5);
    _actTimer = Timer(Duration(seconds: gap), () {
      if (!mounted) return;
      if (_isIdle && _tapAsset == null) {
        var next = _IdleAct.values[_random.nextInt(_IdleAct.values.length)];
        if (next == _act) {
          next = _IdleAct.values[
              (_IdleAct.values.indexOf(next) + 1) % _IdleAct.values.length];
        }
        setState(() => _act = next);
        // 带台词的动作偶尔配一句气泡（约三成），其余安静地动
        final line = next.line;
        if (line != null && _bubble == null && _random.nextInt(10) < 3) {
          _showBubble(line, const Duration(milliseconds: 2200));
        }
      }
      _scheduleAct();
    });
  }

  void _showBubble(String text, Duration hold) {
    _bubbleTimer?.cancel();
    _bubbleClearTimer?.cancel();
    if (mounted) {
      setState(() {
        _bubble = text;
        _bubbleLeaving = false;
        _bubbleSeq++;
        // 换对话就换人物动作：按台词映射专属动作并重新播放
        _speechAct = _actForLine(text);
      });
      _speechAnim.forward(from: 0);
    }
    _bubbleTimer = Timer(hold, _hideBubble);
  }

  /// 消失走「化作水滴落下」动画（约 430ms）再真正移除，时长逻辑不变。
  void _hideBubble() {
    _bubbleTimer?.cancel();
    if (!mounted || _bubble == null || _bubbleLeaving) return;
    setState(() => _bubbleLeaving = true);
    _bubbleClearTimer?.cancel();
    _bubbleClearTimer = Timer(const Duration(milliseconds: 450), () {
      if (mounted) {
        setState(() {
          _bubble = null;
          _bubbleLeaving = false;
          _speechAct = null;
        });
      }
    });
  }

  void _onTap() {
    final now = DateTime.now();
    _tapStreak = (_lastTapAt != null &&
            now.difference(_lastTapAt!) < const Duration(milliseconds: 1600))
        ? _tapStreak + 1
        : 1;
    _lastTapAt = now;

    // 连点反应升级：1–2 次随机互动，3–4 次害羞躲，5 次以上缩起来求饶
    if (_tapStreak >= 5) {
      _tapKind = 3;
      _tapAsset = MascotMood.fail.asset;
      _showBubble('别戳啦，我躲起来了…', const Duration(milliseconds: 2400));
    } else if (_tapStreak >= 3) {
      _tapKind = 3;
      _tapAsset = MascotMood.fail.asset;
      _showBubble('好痒，别戳啦', const Duration(milliseconds: 2200));
    } else {
      _tapKind = _random.nextInt(5);
      _tapAsset = switch (_tapKind) {
        2 => MascotMood.done.asset, // 挥手
        4 => MascotMood.upscale.asset, // 擦玉璧
        _ => null,
      };
      final line = switch (_tapKind) {
        1 => '转个圈给你看',
        2 => '嗨～',
        4 => '玉璧擦亮啦',
        _ => _tapLines[_random.nextInt(_tapLines.length)],
      };
      _showBubble(_isIdle ? line : widget.mood.bubble,
          const Duration(milliseconds: 2200));
    }
    setState(() {});
    _tapAnim.forward(from: 0);
    _tapAssetTimer?.cancel();
    _tapAssetTimer = Timer(const Duration(milliseconds: 1700), () {
      if (mounted) setState(() => _tapAsset = null);
    });
  }

  @override
  void dispose() {
    _breath.dispose();
    _tapAnim.dispose();
    _speechAnim.dispose();
    _bubbleTimer?.cancel();
    _bubbleClearTimer?.cancel();
    _idleTimer?.cancel();
    _actTimer?.cancel();
    _tapAssetTimer?.cancel();
    super.dispose();
  }

  String get _asset {
    if (_tapAsset != null) return _tapAsset!;
    // 台词专属表情素材：闲时/深夜/完成/失败时随台词切换；
    // 生成/超分进程中保持进程素材，专属动作只走变换不打断状态
    if (_speechAct != null &&
        widget.mood != MascotMood.generating &&
        widget.mood != MascotMood.upscale) {
      return _speechAct!.asset;
    }
    if (_isIdle) {
      // 深夜以打哈欠素材为主，伸懒腰/擦玉璧动作时短暂换素材添变化
      if (widget.mood == MascotMood.night &&
          _act != _IdleAct.stretch &&
          _act != _IdleAct.droplet) {
        return MascotMood.night.asset;
      }
      return _act.asset;
    }
    return widget.mood.asset;
  }

  /// 当前动作的变换：呼吸浮动为底，叠加动作与点按互动。
  Matrix4 _transform(double t) {
    var dx = 0.0, dy = -4 * t, rot = 0.012 * (t - 0.5), scale = 1.0;
    if (_isIdle && _tapAsset == null) {
      switch (_act) {
        case _IdleAct.sway:
          rot += 0.05 * (t - 0.5) * 2;
          dx += 3 * (t - 0.5) * 2;
        case _IdleAct.look:
          dx += -5 + 10 * t;
          rot += 0.03 * (t - 0.5) * 2;
        case _IdleAct.stretch:
          dy += -6 * t;
          scale += 0.03 * t;
        case _IdleAct.droplet:
          rot += 0.04 * sin(t * pi * 2);
          dy += -2 * t;
        case _IdleAct.daydream:
          rot += 0.035;
          dy += -2 * t;
        case _IdleAct.breathe:
          scale += 0.012 * t;
      }
    }
    // 对话专属动作层：一次性动作 + 气泡在场期间的残留姿态，
    // 每句台词动作都不同（前倾/缓摆/小跳/上浮/转圈/点头/下沉…）
    final act = _speechAct;
    if (act != null && _bubble != null) {
      final p = _speechAnim.value;
      final s1 = sin(p * pi); // 一次性起伏
      switch (act) {
        case _SpeechAct.invite: // 前倾探身
          dx -= 5 * s1;
          dy -= 3 * s1;
          rot -= 0.05 * s1;
          scale += 0.03 * s1;
        case _SpeechAct.motto: // 水纹缓摆
          rot += 0.045 * sin(p * pi * 2);
          dx += 3 * sin(p * pi * 2);
        case _SpeechAct.encounter: // 小跳迎接
          dy -= 12 * s1;
          rot += 0.06 * sin(p * pi * 2);
        case _SpeechAct.floatUp: // 缓缓上浮
          dy -= 7 * Curves.easeOut.transform(p) + 2 * t;
          rot += 0.03 * s1;
        case _SpeechAct.shuffle: // 转一圈
          rot += p * pi * 2;
          dy -= 5 * s1;
        case _SpeechAct.ready: // 点头两次
          rot += 0.07 * sin(p * pi * 4).abs() * (1 - p);
          dy -= 2 * s1;
        case _SpeechAct.calm: // 沉静下沉慢呼吸
          dy += 3 * s1;
          scale -= 0.015 * s1;
        case _SpeechAct.stretch: // 伸懒腰上拔
          dy -= 9 * s1;
          scale += 0.04 * s1;
        case _SpeechAct.polish: // 擦拭点头
          rot += 0.06 * sin(p * pi * 3);
          dy -= 3 * s1;
        case _SpeechAct.daydream: // 托腮歪头
          rot += 0.06 * s1;
          dx -= 3 * s1;
        case _SpeechAct.look: // 探头看向你
          dx -= 7 * s1;
          rot -= 0.04 * s1;
        case _SpeechAct.curious: // 歪头疑问
          rot += 0.09 * s1;
          dy -= 2 * s1;
        case _SpeechAct.found: // 被发现弹跳
          dy -= 15 * s1;
          scale += 0.05 * s1;
        case _SpeechAct.sparkle: // 闪烁点头
          rot += 0.05 * sin(p * pi * 4);
          scale += 0.025 * s1;
        case _SpeechAct.happy: // 挥手摇摆
          rot += 0.09 * sin(p * pi * 3);
          dy -= 5 * s1;
        case _SpeechAct.again: // 探身眨眼式前倾
          dx -= 6 * s1;
          scale += 0.035 * s1;
          rot -= 0.03 * s1;
        case _SpeechAct.spin: // 转圈
          rot += p * pi * 2;
          dy -= 7 * s1;
        case _SpeechAct.wave: // 挥手轻晃
          rot += 0.10 * sin(p * pi * 3);
        case _SpeechAct.shy: // 害羞缩躲
          scale -= 0.09 * s1;
          dx += 6 * s1;
          rot -= 0.05 * s1;
        case _SpeechAct.hide: // 缩起来
          scale -= 0.16 * s1;
          dx += 9 * s1;
          dy += 4 * s1;
        case _SpeechAct.generating: // 托腮微晃
          rot += 0.04 * sin(p * pi * 2);
          dy -= 2 * s1;
        case _SpeechAct.done: // 举手庆祝跳
          dy -= 14 * s1;
          rot += 0.07 * sin(p * pi * 2);
          scale += 0.04 * s1;
        case _SpeechAct.upscale: // 打磨擦拭
          rot += 0.06 * sin(p * pi * 3);
          dy -= 3 * s1;
        case _SpeechAct.comfort: // 轻拍安慰
          dx -= 4 * sin(p * pi * 2).abs();
          rot -= 0.04 * s1;
        case _SpeechAct.yawn: // 打哈欠下沉
          dy += 5 * s1;
          scale -= 0.02 * s1;
          rot += 0.03 * s1;
      }
    }
    // 点按互动：一条曲线驱动弹跳/转圈/害羞
    final a = _tapAnim.value;
    if (a > 0 && a < 1) {
      final s = sin(a * pi);
      switch (_tapKind) {
        case 0: // 弹跳
          dy -= 14 * s;
          scale += 0.05 * s;
        case 1: // 转圈
          rot += a * pi * 2;
          dy -= 6 * s;
        case 2: // 挥手轻晃
          rot += 0.08 * sin(a * pi * 3);
        case 3: // 害羞缩躲
          scale -= 0.10 * s;
          dx += 6 * s;
          rot -= 0.05 * s;
        case 4: // 擦玉璧点头
          rot += 0.06 * sin(a * pi * 2);
          dy -= 3 * s;
      }
    }
    return Matrix4.identity()
      ..translate(dx, dy)
      ..rotateZ(rot)
      ..scale(scale);
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: GestureDetector(
        // 命中区只剩小人本体（72×88，审计 UI P1）：deferToChild 让
        // 本体外透明区域穿透，不再吃掉点按进沉浸/横滑翻图；
        // 气泡溢出盒外显示（clip none），不扩大命中区。
        behavior: HitTestBehavior.deferToChild,
        onTap: _onTap,
        child: SizedBox(
          width: 72,
          height: 88,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                right: 0,
                bottom: 0,
                child: AnimatedBuilder(
                  animation: Listenable.merge([_breath, _tapAnim, _speechAnim]),
                  builder: (c, child) {
                    final t = Curves.easeInOut.transform(_breath.value);
                    return Transform(
                      transform: _transform(t),
                      alignment: Alignment.bottomCenter,
                      child: child,
                    );
                  },
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 380),
                    switchInCurve: AppMotion.ease,
                    switchOutCurve: AppMotion.ease,
                    child: Image.asset(
                      _asset,
                      key: ValueKey(_asset),
                      height: 88,
                      fit: BoxFit.contain,
                      cacheHeight: 264,
                    ),
                  ),
                ),
              ),
              if (_bubble case final bubble?)
                Positioned(
                  right: 0,
                  bottom: 92,
                  child: _DropletBubble(
                    key: ValueKey(_bubbleSeq),
                    text: bubble,
                    mood: widget.mood,
                    leaving: _bubbleLeaving,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 对话气泡专属动画（水滴 / 涟漪意象）：
/// - 出现：从小人方向一滴水凝聚成形——小水滴粒子汇拢、涟漪扩散，
///   气泡弹性缩放展开，文字逐字淡入上浮；
/// - 停留：轻微呼吸浮动（上下 ±1.5px + 极轻缩放），不抢眼；
/// - 消失：收成水滴向小人方向落下消散，尾巴先缩、涟漪收尾；
/// - 色调随状态微差：完成浅蓝、失败暖灰、深夜雾蓝，其余瓷白。
/// 只动 Transform/Opacity + 小范围 CustomPaint，RepaintBoundary 隔离。
class _DropletBubble extends StatefulWidget {
  final String text;
  final MascotMood mood;
  final bool leaving;
  const _DropletBubble({
    super.key,
    required this.text,
    required this.mood,
    required this.leaving,
  });

  @override
  State<_DropletBubble> createState() => _DropletBubbleState();
}

class _DropletBubbleState extends State<_DropletBubble>
    with TickerProviderStateMixin {
  late final AnimationController _in = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 660),
  )..forward();
  late final AnimationController _out = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 430),
  );
  late final AnimationController _float = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat(reverse: true);

  @override
  void didUpdateWidget(_DropletBubble old) {
    super.didUpdateWidget(old);
    if (widget.leaving && !old.leaving) _out.forward(from: 0);
  }

  @override
  void dispose() {
    _in.dispose();
    _out.dispose();
    _float.dispose();
    super.dispose();
  }

  /// 状态色调：(底色, 描边, 文字, 水滴/涟漪色)
  (Color, Color, Color, Color) get _tone => switch (widget.mood) {
        MascotMood.done => (
            const Color(0xD9EAF4FB),
            const Color(0xFFB9D9EE),
            const Color(0xFF2C5A75),
            const Color(0xFF7FB6D9),
          ),
        MascotMood.fail => (
            const Color(0xD9F7F1EA),
            const Color(0xFFE4D5C4),
            const Color(0xFF6B5847),
            const Color(0xFFC9AE93),
          ),
        MascotMood.night => (
            const Color(0xD9E9EFF5),
            const Color(0xFFC3D2E2),
            const Color(0xFF44586E),
            const Color(0xFF93AEC9),
          ),
        _ => (
            const Color(0xD9FFFFFF),
            const Color(0xFFD8E6EA),
            const Color(0xFF33565F),
            const Color(0xFF8FC3CC),
          ),
      };

  @override
  Widget build(BuildContext context) {
    final (bg, border, fg, drop) = _tone;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: Listenable.merge([_in, _out, _float]),
        builder: (context, _) {
          final tin = _in.value;
          final tout = Curves.easeIn.transform(_out.value);
          // 凝聚：0→0.45 水滴成形（小而圆），0.45→1 弹性展开成气泡
          final form = Curves.easeOut.transform((tin / 0.45).clamp(0, 1));
          final expand =
              Curves.elasticOut.transform(((tin - 0.35) / 0.65).clamp(0, 1));
          var scale = 0.25 + 0.35 * form + 0.40 * expand;
          // 化滴消散：收小并向小人（右下）落下
          scale *= 1 - 0.72 * tout;
          final floatDy = -1.5 + 3 * Curves.easeInOut.transform(_float.value);
          final dx = 26 * (1 - form) + 14 * tout;
          final dy = 30 * (1 - form) + floatDy * expand + 26 * tout;
          final opacity = (form * (1 - tout)).clamp(0.0, 1.0);
          // 逐字浮现：展开后半程逐字淡入上浮
          final chars = widget.text.characters.toList();
          final textP = ((tin - 0.45) / 0.55).clamp(0.0, 1.0);
          return Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: Offset(dx, dy),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 涟漪 + 水滴粒子（凝聚与消散时）
                  Positioned(
                    right: -14,
                    bottom: -16,
                    child: CustomPaint(
                      size: const Size(72, 44),
                      painter: _RipplePainter(
                        inP: tin,
                        outP: _out.value,
                        color: drop,
                      ),
                    ),
                  ),
                  Transform.scale(
                    scale: scale,
                    alignment: Alignment.bottomRight,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Container(
                          constraints: const BoxConstraints(maxWidth: 98),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 6),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(16),
                              topRight: Radius.circular(16),
                              bottomLeft: Radius.circular(16),
                              bottomRight: Radius.circular(5),
                            ),
                            border: Border.all(color: border, width: 0.8),
                            boxShadow: [
                              BoxShadow(
                                color: drop.withValues(alpha: 0.22),
                                blurRadius: 10,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: RichText(
                            text: TextSpan(
                              children: [
                                for (var i = 0; i < chars.length; i++)
                                  TextSpan(
                                    text: chars[i],
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      height: 1.35,
                                      fontWeight: FontWeight.w600,
                                      color: fg.withValues(
                                        alpha:
                                            ((textP * (chars.length + 2) - i) /
                                                    2)
                                                .clamp(0.0, 1.0),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        // 水滴尾巴：指向右下小人，消散时先缩
                        Positioned(
                          right: 2,
                          bottom: -5,
                          child: Transform.scale(
                            scale: (1 - tout) * expand,
                            alignment: Alignment.topCenter,
                            child: CustomPaint(
                              size: const Size(13, 11),
                              painter: _TailPainter(color: bg, border: border),
                            ),
                          ),
                        ),
                        // 气泡左上小水滴高光
                        Positioned(
                          left: 7,
                          top: 5,
                          child: Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: drop.withValues(alpha: 0.5 * expand),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 涟漪扩散 + 三颗小水滴汇拢/散开。
class _RipplePainter extends CustomPainter {
  final double inP;
  final double outP;
  final Color color;
  const _RipplePainter(
      {required this.inP, required this.outP, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.62, size.height * 0.55);
    // 出现涟漪：两圈椭圆扩散淡出
    for (var i = 0; i < 2; i++) {
      final p = ((inP - i * 0.18) / 0.55).clamp(0.0, 1.0);
      if (p <= 0 || p >= 1) continue;
      final r = 6 + 26 * Curves.easeOut.transform(p);
      canvas.drawOval(
        Rect.fromCenter(center: center, width: r * 2, height: r * 0.72),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1
          ..color = color.withValues(alpha: 0.45 * (1 - p)),
      );
    }
    // 消散涟漪：一圈收尾
    if (outP > 0.35) {
      final p = ((outP - 0.35) / 0.65).clamp(0.0, 1.0);
      final r = 4 + 20 * Curves.easeOut.transform(p);
      canvas.drawOval(
        Rect.fromCenter(
            center: center + const Offset(8, 10),
            width: r * 2,
            height: r * 0.72),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0
          ..color = color.withValues(alpha: 0.4 * (1 - p)),
      );
    }
    // 小水滴粒子：凝聚时从四周汇向气泡尾，消散时向下散开
    const seeds = [(-20.0, -12.0), (-6.0, -20.0), (14.0, -14.0)];
    for (final (sx, sy) in seeds) {
      double x, y, a;
      if (outP > 0) {
        final p = Curves.easeIn.transform(outP);
        x = center.dx + sx * 0.3 + sx * 0.5 * p;
        y = center.dy + sy * 0.3 + 22 * p;
        a = 0.55 * (1 - p);
      } else {
        final p = Curves.easeOut.transform((inP / 0.5).clamp(0.0, 1.0));
        if (p >= 1) continue;
        x = center.dx + sx * (1 - p);
        y = center.dy + sy * (1 - p);
        a = 0.6 * (1 - p * 0.6);
      }
      canvas.drawCircle(
        Offset(x, y),
        2.1,
        Paint()..color = color.withValues(alpha: a),
      );
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) =>
      old.inP != inP || old.outP != outP || old.color != color;
}

/// 气泡水滴尾巴（圆润水滴形，指向小人）。
class _TailPainter extends CustomPainter {
  final Color color;
  final Color border;
  const _TailPainter({required this.color, required this.border});

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..quadraticBezierTo(
          size.width * 0.55, size.height * 0.25, size.width * 0.82, size.height)
      ..quadraticBezierTo(size.width * 0.35, size.height * 0.72,
          size.width * 0.1, size.height * 0.45)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = border,
    );
  }

  @override
  bool shouldRepaint(_TailPainter old) =>
      old.color != color || old.border != border;
}

/// 启动页：看板娘立于涟漪 + 水苍玉 + 以水为墨，以玉为心（定稿图整体呈现），
/// 短暂展示后流体淡入主页，点按可跳过。
class MascotSplash extends StatefulWidget {
  final VoidCallback onDone;
  const MascotSplash({super.key, required this.onDone});

  @override
  State<MascotSplash> createState() => _MascotSplashState();
}

class _MascotSplashState extends State<MascotSplash> {
  bool _visible = false;
  bool _leaving = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _visible = true);
    });
    _timer = Timer(const Duration(milliseconds: 1900), _leave);
  }

  void _leave() {
    if (_leaving || !mounted) return;
    _leaving = true;
    _timer?.cancel();
    widget.onDone();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _leave,
      child: Container(
        color: const Color(0xFFF7F4EC),
        child: AnimatedOpacity(
          opacity: _visible ? 1 : 0,
          duration: const Duration(milliseconds: 650),
          curve: AppMotion.ease,
          child: AnimatedScale(
            scale: _visible ? 1 : 1.035,
            duration: const Duration(milliseconds: 1400),
            curve: AppMotion.ease,
            child: Image.asset(
              'assets/mascot/splash.webp',
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              cacheWidth: 720,
            ),
          ),
        ),
      ),
    );
  }
}

/// 空状态陪伴：全身看板娘 + 文案（画廊空 / 主页无图 / 未登录）。
class MascotEmpty extends StatelessWidget {
  final String text;
  final double height;
  const MascotEmpty({super.key, required this.text, this.height = 250});

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Image.asset(
        'assets/mascot/full.webp',
        height: height,
        fit: BoxFit.contain,
        cacheHeight: 750,
      ),
      const SizedBox(height: 14),
      Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: kGrayMascot, height: 1.6, fontSize: 14),
      ),
    ]);
  }
}

const Color kGrayMascot = Color(0xFF6E6E73);

/// 账户默认头像：看板娘面部。
class MascotAvatar extends StatelessWidget {
  final double size;
  const MascotAvatar({super.key, this.size = 52});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: const Color(0xFFBFD9DE), width: 1.2),
        boxShadow: const [
          BoxShadow(
              color: Color(0x1F4F7F83), blurRadius: 10, offset: Offset(0, 6)),
        ],
      ),
      child: ClipOval(
        child: Image.asset(
          'assets/mascot/face.webp',
          fit: BoxFit.cover,
          cacheWidth: 156,
        ),
      ),
    );
  }
}

/// 关于页看板娘卡：横幅图（点按展开/收起）+ 配色 + 一句话。
/// beta.9 设置审计 P0-5：默认矮横幅不再占 1.5 屏；P1-12 色卡点按复制色值。
class MascotAboutCard extends StatefulWidget {
  /// 色卡复制回调（设置页弹提示）；null 时只复制不提示。
  final ValueChanged<String>? onCopyColor;
  const MascotAboutCard({super.key, this.onCopyColor});

  @override
  State<MascotAboutCard> createState() => _MascotAboutCardState();
}

class _MascotAboutCardState extends State<MascotAboutCard> {
  bool _expanded = false;

  static const _palette = <(Color, String)>[
    (Color(0xFFF7F4EC), '米白'),
    (Color(0xFFDDE8E6), '雾白'),
    (Color(0xFF7CABA6), '苍青'),
    (Color(0xFF4F7F83), '深水青'),
    (Color(0xFF8AA9B3), '发色'),
  ];

  static String _hex(Color c) =>
      '#${c.value.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      GestureDetector(
        onTap: () => setState(() => _expanded = !_expanded),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic,
            height: _expanded ? 300 : 132,
            width: double.infinity,
            child: Image.asset(
              'assets/mascot/about.webp',
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              cacheWidth: 720,
            ),
          ),
        ),
      ),
      const SizedBox(height: 10),
      Row(children: [
        const Text('水苍玉 · 看板娘',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        Text(_expanded ? '点图收起' : '点图展开',
            style: TextStyle(fontSize: 11.5, color: kGrayMascot)),
      ]),
      const SizedBox(height: 4),
      const Text(
        '苍青长发低束，玉璧小发饰，水滴耳坠。以水为墨，以玉为心——陪你把灵感慢慢画出来。',
        style: TextStyle(fontSize: 12.5, color: kGrayMascot, height: 1.55),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          for (final (color, name) in _palette) ...[
            GestureDetector(
              onTap: () {
                final hex = _hex(color);
                Clipboard.setData(ClipboardData(text: hex));
                widget.onCopyColor?.call('$name $hex 已复制');
              },
              child: Column(children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0xFFE3E3E8)),
                  ),
                ),
                const SizedBox(height: 4),
                Text(name,
                    style: const TextStyle(fontSize: 10.5, color: kGrayMascot)),
              ]),
            ),
            const SizedBox(width: 12),
          ],
        ],
      ),
    ]);
  }
}
