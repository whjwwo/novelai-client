/// 内置精简词库（v1）。完整版后续在设置里下载 ffdkj tag.sqlite 更新。
/// category: 0 常规 / 1 画师 / 3 版权 / 4 角色 / 5 元数据
class TagItem {
  final String en;
  final String cn;
  final String pinyin;
  final int category;
  final int count;
  final String source; // '' 内置精简；'对照表' ffdkj；'amenorira'；'法典'
  final String note; // amenorira 注释（可空）
  const TagItem(this.en, this.cn, this.pinyin, this.category, this.count,
      {this.source = '', this.note = ''});
  String get initials =>
      pinyin.split(' ').map((s) => s.isEmpty ? '' : s[0]).join();
}

const List<TagItem> kTags = [
  TagItem('1girl', '一个女孩', 'yi ge nv hai', 0, 7200000),
  TagItem('solo', '单人', 'dan ren', 0, 5800000),
  TagItem('long hair', '长发', 'chang fa', 0, 4900000),
  TagItem('silver hair', '银发', 'yin fa', 0, 980000),
  TagItem('white hair', '白发', 'bai fa', 0, 1100000),
  TagItem('black hair', '黑发', 'hei fa', 0, 2100000),
  TagItem('blonde hair', '金发', 'jin fa', 0, 1600000),
  TagItem('red eyes', '红眼', 'hong yan', 0, 1200000),
  TagItem('blue eyes', '蓝眼', 'lan yan', 0, 1900000),
  TagItem('purple eyes', '紫眼', 'zi yan', 0, 640000),
  TagItem('looking at viewer', '看向观众', 'kan xiang guan zhong', 0, 4600000),
  TagItem('smile', '微笑', 'wei xiao', 0, 3400000),
  TagItem('blush', '脸红', 'lian hong', 0, 3100000),
  TagItem('maid', '女仆', 'nv pu', 0, 620000),
  TagItem('maid headdress', '女仆头饰', 'nv pu tou shi', 0, 380000),
  TagItem('dress', '连衣裙', 'lian yi qun', 0, 2800000),
  TagItem('white dress', '白裙', 'bai qun', 0, 720000),
  TagItem('school uniform', '校服', 'xiao fu', 0, 980000),
  TagItem('thighhighs', '过膝袜', 'guo xi wa', 0, 1500000),
  TagItem('high heels', '高跟鞋', 'gao gen xie', 0, 680000),
  TagItem('upper body', '上半身', 'shang ban shen', 0, 2600000),
  TagItem('full body', '全身', 'quan shen', 0, 1900000),
  TagItem('cowboy shot', '牛仔镜头', 'niu zai jing tou', 0, 1400000),
  TagItem('close-up', '特写', 'te xie', 0, 1100000),
  TagItem('from above', '俯视', 'fu shi', 0, 720000),
  TagItem('from side', '侧面', 'ce mian', 0, 540000),
  TagItem('looking back', '回头', 'hui tou', 0, 460000),
  TagItem('candlelight', '烛光', 'zhu guang', 0, 98000),
  TagItem('candle', '蜡烛', 'la zhu', 0, 98000),
  TagItem('warm light', '暖光', 'nuan guang', 0, 58000),
  TagItem('rim light', '轮廓光', 'lun kuo guang', 0, 41000),
  TagItem('backlighting', '逆光', 'ni guang', 0, 210000),
  TagItem('night', '夜晚', 'ye wan', 0, 498000),
  TagItem('indoors', '室内', 'shi nei', 0, 2400000),
  TagItem('outdoors', '室外', 'shi wai', 0, 2100000),
  TagItem('detailed face', '精致面部', 'jing zhi mian bu', 0, 320000),
  TagItem('hair ribbon', '发带', 'fa dai', 0, 176000),
  TagItem('braid', '辫子', 'bian zi', 0, 720000),
  TagItem('pointy ears', '尖耳朵', 'jian er duo', 0, 640000),
  TagItem('animal ears', '兽耳', 'shou er', 0, 1200000),
  TagItem('cat ears', '猫耳', 'mao er', 0, 780000),
  TagItem('wings', '翅膀', 'chi bang', 0, 890000),
  TagItem('halo', '光环', 'guang huan', 0, 520000),
  TagItem('sitting', '坐着', 'zuo zhe', 0, 2700000),
  TagItem('standing', '站立', 'zhan li', 0, 2300000),
  TagItem('lying', '躺着', 'tang zhe', 0, 980000),
  TagItem('bed', '床', 'chuang', 0, 760000),
  TagItem('window', '窗户', 'chuang hu', 0, 640000),
  TagItem('rain', '雨', 'yu', 0, 380000),
  TagItem('snow', '雪', 'xue', 0, 340000),
  TagItem('flower', '花', 'hua', 0, 920000),
  TagItem('cherry blossoms', '樱花', 'ying hua', 0, 410000),
  TagItem('izayoi sakuya', '十六夜咲夜', 'shi liu ye xiao ye', 4, 52913),
  TagItem('hatsune miku', '初音未来', 'chu yin wei lai', 4, 210000),
  TagItem('hakurei reimu', '博丽灵梦', 'bo li ling meng', 4, 140000),
  TagItem('kirisame marisa', '雾雨魔理沙', 'wu yu mo li sha', 4, 98000),
  TagItem('kafka (honkai: star rail)', '卡芙卡', 'ka fu ka', 4, 8005),
  TagItem('feixiao (honkai: star rail)', '飞霄', 'fei xiao', 4, 1666),
  TagItem('touhou', '东方', 'dong fang', 3, 890000),
  TagItem('honkai: star rail', '崩坏星穹铁道', 'beng huai xing qiong tie dao', 3, 180000),
  TagItem('vocaloid', '虚拟歌姬', 'xu ni ge ji', 3, 340000),
  TagItem('genshin impact', '原神', 'yuan shen', 3, 420000),
  TagItem('wlop', '画师wlop', 'hua shi', 1, 42000),
  TagItem('kitsune-neko', '画师kitsune-neko', 'hua shi', 1, 320),
  TagItem('ddcc0123', '画师ddcc0123', 'hua shi', 1, 269),
  TagItem('refeia', '画师refeia', 'hua shi', 1, 18000),
  TagItem('highres', '高分辨率', 'gao fen bian lv', 5, 6800000),
  TagItem('absurdres', '超高分辨率', 'chao gao fen bian lv', 5, 4200000),
  TagItem('lowres', '低分辨率', 'di fen bian lv', 5, 980000),
  TagItem('bad anatomy', '人体结构差', 'ren ti jie gou cha', 5, 1200000),
  TagItem('bad hands', '手部差', 'shou bu cha', 5, 1100000),
  TagItem('watermark', '水印', 'shui yin', 5, 640000),
  TagItem('signature', '签名', 'qian ming', 5, 520000),
  TagItem('blurry', '模糊', 'mo hu', 5, 480000),
  TagItem('masterpiece', '杰作', 'jie zuo', 5, 2100000),
  TagItem('very aesthetic', '极具美感', 'ji ju mei gan', 5, 980000),
  TagItem('depthness', '深度感', 'shen du gan', 5, 120000),
  TagItem('semi-realistic', '半写实', 'ban xie shi', 0, 260000),
  TagItem('painterly', '绘画感', 'hui hua gan', 0, 98000),
  TagItem('oil painting (medium)', '油画', 'you hua', 0, 180000),
  TagItem('watercolor (medium)', '水彩', 'shui cai', 0, 220000),
  TagItem('cinematic lighting', '电影光影', 'dian ying guang ying', 0, 160000),
  TagItem('depth of field', '景深', 'jing shen', 0, 890000),
  TagItem('bokeh', '散景', 'san jing', 0, 210000),
];

String categoryName(int c) {
  switch (c) {
    case 1:
      return '画师';
    case 3:
      return '版权';
    case 4:
      return '角色';
    case 5:
      return '元数据';
    default:
      return '常规';
  }
}

/// 精简词库预计算（v0.8.60）：小写名/去空格拼音/首字母只算一次，
/// searchTags 每键调用不再逐条 toLowerCase/replaceAll/split。
final List<String> _kEnLower = [for (final t in kTags) t.en.toLowerCase()];
final List<String> _kPyFlat = [
  for (final t in kTags) t.pinyin.replaceAll(' ', '')
];
final List<String> _kInitials = [for (final t in kTags) t.initials];

List<TagItem> searchTags(String query, int? category) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final scored = <(int, TagItem)>[];
  for (var i = 0; i < kTags.length; i++) {
    final t = kTags[i];
    if (category != null && t.category != category) continue;
    var score = -1;
    final en = _kEnLower[i];
    final py = _kPyFlat[i];
    if (en.startsWith(q) || t.cn.startsWith(q) || py.startsWith(q)) {
      score = 3;
    } else if (_kInitials[i].startsWith(q) ||
        en.contains(q) ||
        t.cn.contains(q)) {
      score = 2;
    } else if (py.contains(q)) {
      score = 1;
    }
    if (score >= 0) scored.add((score, t));
  }
  scored.sort((a, b) {
    final s = b.$1.compareTo(a.$1);
    return s != 0 ? s : b.$2.count.compareTo(a.$2.count);
  });
  return scored.map((e) => e.$2).toList();
}

Map<int, int> tagCategoryCounts(String query) {
  final all = searchTags(query, null);
  final counts = <int, int>{};
  for (final t in all) {
    counts[t.category] = (counts[t.category] ?? 0) + 1;
  }
  return counts;
}
