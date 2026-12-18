import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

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
  final Random _random = Random();

  String? _bubble;
  Timer? _bubbleTimer;
  Timer? _idleTimer;
  Timer? _actTimer;
  Timer? _tapAssetTimer;

  _IdleAct _act = _IdleAct.breathe;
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
    _showBubble(_nextIdleLine(), const Duration(milliseconds: 3600));
    _scheduleIdleBubble();
    _scheduleAct();
  }

  @override
  void didUpdateWidget(MascotCompanion old) {
    super.didUpdateWidget(old);
    if (old.mood != widget.mood) {
      final hold = switch (widget.mood) {
        MascotMood.done || MascotMood.fail =>
          const Duration(milliseconds: 3500),
        MascotMood.generating || MascotMood.upscale =>
          const Duration(seconds: 4),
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
    // 闲时 32–52 秒随机说一句，停留 3.6 秒必消失，不刷屏
    final gap = 32 + _random.nextInt(21);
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
              const Duration(milliseconds: 3600));
        } else {
          _showBubble(_nextIdleLine(), const Duration(milliseconds: 3600));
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
          next = _IdleAct
              .values[(_IdleAct.values.indexOf(next) + 1) % _IdleAct.values.length];
        }
        setState(() => _act = next);
        // 带台词的动作偶尔配一句气泡（约三成），其余安静地动
        final line = next.line;
        if (line != null && _bubble == null && _random.nextInt(10) < 3) {
          _showBubble(line, const Duration(milliseconds: 3000));
        }
      }
      _scheduleAct();
    });
  }

  void _showBubble(String text, Duration hold) {
    _bubbleTimer?.cancel();
    if (mounted) setState(() => _bubble = text);
    _bubbleTimer = Timer(hold, _hideBubble);
  }

  void _hideBubble() {
    _bubbleTimer?.cancel();
    if (mounted && _bubble != null) setState(() => _bubble = null);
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
      _showBubble('别戳啦，我躲起来了…', const Duration(milliseconds: 3200));
    } else if (_tapStreak >= 3) {
      _tapKind = 3;
      _tapAsset = MascotMood.fail.asset;
      _showBubble('好痒，别戳啦', const Duration(milliseconds: 3000));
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
      _showBubble(
          _isIdle ? line : widget.mood.bubble,
          const Duration(milliseconds: 3000));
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
    _bubbleTimer?.cancel();
    _idleTimer?.cancel();
    _actTimer?.cancel();
    _tapAssetTimer?.cancel();
    super.dispose();
  }

  String get _asset {
    if (_tapAsset != null) return _tapAsset!;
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
        behavior: HitTestBehavior.opaque,
        onTap: _onTap,
        child: SizedBox(
          width: 132,
          height: 168,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                right: 2,
                bottom: 0,
                child: AnimatedBuilder(
                  animation: Listenable.merge([_breath, _tapAnim]),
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
                      height: 122,
                      fit: BoxFit.contain,
                      cacheHeight: 366,
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 44,
                top: 0,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 260),
                  switchInCurve: AppMotion.fluidSpring,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.82, end: 1).animate(anim),
                      alignment: Alignment.bottomRight,
                      child: child,
                    ),
                  ),
                  child: _bubble == null
                      ? const SizedBox.shrink(key: ValueKey('no-bubble'))
                      : Container(
                          key: ValueKey(_bubble),
                          constraints: const BoxConstraints(maxWidth: 118),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: const Color(0xF2FFFFFF),
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(14),
                              topRight: Radius.circular(14),
                              bottomLeft: Radius.circular(14),
                              bottomRight: Radius.circular(4),
                            ),
                            border: Border.all(
                                color: const Color(0xFFD8E6EA), width: 0.7),
                            boxShadow: const [
                              BoxShadow(
                                  color: Color(0x14000000),
                                  blurRadius: 14,
                                  offset: Offset(0, 5)),
                            ],
                          ),
                          child: Text(
                            _bubble!,
                            style: const TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF33565F),
                            ),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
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
              color: Color(0x1F4F7F83), blurRadius: 16, offset: Offset(0, 6)),
        ],
      ),
      child: ClipOval(
        child: Image.asset(
          'assets/mascot/face.webp',
          fit: BoxFit.cover,
          cacheWidth: 216,
        ),
      ),
    );
  }
}

/// 关于页看板娘卡：大图 + 配色 + 一句话。
class MascotAboutCard extends StatelessWidget {
  const MascotAboutCard({super.key});

  static const _palette = <(Color, String)>[
    (Color(0xFFF7F4EC), '米白'),
    (Color(0xFFDDE8E6), '雾白'),
    (Color(0xFF7CABA6), '苍青'),
    (Color(0xFF4F7F83), '深水青'),
    (Color(0xFF8AA9B3), '发色'),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Image.asset(
          'assets/mascot/about.webp',
          height: 300,
          width: double.infinity,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          cacheWidth: 720,
        ),
      ),
      const SizedBox(height: 12),
      const Text('水苍玉 · 看板娘',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      const Text(
        '苍青长发低束，玉璧小发饰，水滴耳坠。以水为墨，以玉为心——陪你把灵感慢慢画出来。',
        style: TextStyle(fontSize: 12.5, color: kGrayMascot, height: 1.55),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          for (final (color, name) in _palette) ...[
            Column(children: [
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
                  style: const TextStyle(fontSize: 10, color: kGrayMascot)),
            ]),
            const SizedBox(width: 12),
          ],
        ],
      ),
    ]);
  }
}
