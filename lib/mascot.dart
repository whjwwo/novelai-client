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

const List<String> _idleLines = [
  '今天想画什么？',
  '以水为墨，以玉为心',
  '灵感正等着与你相遇',
  '慢慢来，画面会自己浮现',
];

/// 主页右下 Q 版陪伴小人：呼吸浮动 + 状态气泡 + 点按互动。
/// 动画只动 Transform/Opacity 并 RepaintBoundary 隔离，不重建主页。
class MascotCompanion extends StatefulWidget {
  final MascotMood mood;
  const MascotCompanion({super.key, required this.mood});

  @override
  State<MascotCompanion> createState() => _MascotCompanionState();
}

class _MascotCompanionState extends State<MascotCompanion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat(reverse: true);
  final Random _random = Random();
  String? _bubble;
  Timer? _bubbleTimer;
  Timer? _idleTimer;
  double _tapScale = 1;

  @override
  void initState() {
    super.initState();
    _showBubble(widget.mood.bubble, const Duration(seconds: 4));
    _scheduleIdleBubble();
  }

  @override
  void didUpdateWidget(MascotCompanion old) {
    super.didUpdateWidget(old);
    if (old.mood != widget.mood) {
      // 状态切换时气泡短暂出现：完成/失败 3.5s，生成/超分 4s 后收起不刷屏
      final hold = switch (widget.mood) {
        MascotMood.done || MascotMood.fail => const Duration(milliseconds: 3500),
        _ => const Duration(seconds: 4),
      };
      _showBubble(widget.mood.bubble, hold);
    }
  }

  void _scheduleIdleBubble() {
    _idleTimer?.cancel();
    // 闲时每约 28 秒轻轻说一句，停留 4 秒
    _idleTimer = Timer(const Duration(seconds: 28), () {
      if (!mounted) return;
      if (widget.mood == MascotMood.idle || widget.mood == MascotMood.night) {
        _showBubble(
            widget.mood == MascotMood.night
                ? widget.mood.bubble
                : _idleLines[_random.nextInt(_idleLines.length)],
            const Duration(seconds: 4));
      }
      _scheduleIdleBubble();
    });
  }

  void _showBubble(String text, Duration hold) {
    _bubbleTimer?.cancel();
    if (mounted) setState(() => _bubble = text);
    _bubbleTimer = Timer(hold, () {
      if (mounted) setState(() => _bubble = null);
    });
  }

  void _onTap() {
    setState(() => _tapScale = 1.08);
    Timer(const Duration(milliseconds: 160), () {
      if (mounted) setState(() => _tapScale = 1);
    });
    _showBubble(
        widget.mood == MascotMood.idle
            ? _idleLines[_random.nextInt(_idleLines.length)]
            : widget.mood.bubble,
        const Duration(seconds: 3));
  }

  @override
  void dispose() {
    _breath.dispose();
    _bubbleTimer?.cancel();
    _idleTimer?.cancel();
    super.dispose();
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
                  animation: _breath,
                  builder: (c, child) {
                    final t = Curves.easeInOut.transform(_breath.value);
                    return Transform.translate(
                      offset: Offset(0, -4 * t),
                      child: Transform.rotate(
                        angle: 0.012 * (t - 0.5),
                        child: child,
                      ),
                    );
                  },
                  child: AnimatedScale(
                    scale: _tapScale,
                    duration: const Duration(milliseconds: 220),
                    curve: AppMotion.fluidSpring,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 380),
                      switchInCurve: AppMotion.ease,
                      switchOutCurve: AppMotion.ease,
                      child: Image.asset(
                        widget.mood.asset,
                        key: ValueKey(widget.mood),
                        height: 122,
                        fit: BoxFit.contain,
                        cacheHeight: 366,
                      ),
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
                      ? const SizedBox.shrink()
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
