import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';
import 'app_settings.dart';
import 'characters.dart';
import 'theme.dart';

/// AI 助手：对话产出 NovelAI 提示词卡片，填入现有生成流程。
/// 接口为 OpenAI 兼容 /chat/completions，用户在助手设置里自配
/// Base URL / 模型 / 密钥（密钥只进安全存储，不硬编码、不落设置文件）。
/// 规则采用 Xie 的两套：NAI 规范改进版（规则 1–32）+ 思维链改进版，
/// 提炼为系统提示词（原文 85KB 全量发送每轮 token 过大，取其可执行核心）。

class AiPromptCard {
String title;
String baseTag;
String baseNl;
String negative;
List<({String name, String tag, String nl, String uc})> characters;
AiPromptCard({
this.title = '',
this.baseTag = '',
this.baseNl = '',
this.negative = '',
this.characters = const [],
});

Map<String, dynamic> toJson() => {
'title': title,
'baseTag': baseTag,
'baseNl': baseNl,
'negative': negative,
'characters': [
for (final c in characters)
{'name': c.name, 'tag': c.tag, 'nl': c.nl, 'uc': c.uc}
],
};

factory AiPromptCard.fromJson(Map<dynamic, dynamic> j) => AiPromptCard(
title: (j['title']?? '') as String,
baseTag: (j['baseTag']?? j['tag']?? '') as String,
baseNl: (j['baseNl']?? j['nl']?? '') as String,
negative: (j['negative']?? j['uc']?? '') as String,
characters: [
for (final c in (j['characters'] as List? ?? const []))
if (c is Map)
(
name: (c['name']?? '') as String,
tag: (c['tag']?? '') as String,
nl: (c['nl']?? '') as String,
uc: (c['uc']?? '') as String,
)
],
);

/// 填入主页的正面文本：Base tag + nl（开启时）。
String get fillPrompt =>
[baseTag.trim(), if (baseNl.trim().isNotEmpty) baseNl.trim()]
.where((e) => e.isNotEmpty)
.join(', ');

List<CharSlotData> toCharSlots(bool useNl) => [
for (final c in characters)
CharSlotData(
prompt: [c.tag.trim(), if (useNl && c.nl.trim().isNotEmpty) c.nl.trim()]
.where((e) => e.isNotEmpty)
.join(', '),
uc: c.uc.trim(),
)
];
}

class AiMessage {
String role; // user / assistant
String text;
List<AiPromptCard> cards;
AiMessage({required this.role, required this.text, this.cards = const []});
Map<String, dynamic> toJson() => {
'role': role,
'text': text,
'cards': [for (final c in cards) c.toJson()],
};
factory AiMessage.fromJson(Map<dynamic, dynamic> j) => AiMessage(
role: (j['role']?? 'assistant') as String,
text: (j['text']?? '') as String,
cards: [
for (final c in (j['cards'] as List? ?? const []))
if (c is Map) AiPromptCard.fromJson(c)
],
);
}

class AiConversation {
String id;
String title;
String pinned;
List<AiMessage> messages;
AiConversation(
{required this.id,
this.title = '新对话',
this.pinned = '',
List<AiMessage>? messages})
: messages = messages?? [];
Map<String, dynamic> toJson() => {
'id': id,
'title': title,
'pinned': pinned,
'messages': [for (final m in messages) m.toJson()],
};
factory AiConversation.fromJson(Map<dynamic, dynamic> j) => AiConversation(
id: (j['id']?? '') as String,
title: (j['title']?? '新对话') as String,
pinned: (j['pinned']?? '') as String,
messages: [
for (final m in (j['messages'] as List? ?? const []))
if (m is Map) AiMessage.fromJson(m)
],
);
}

/// 解析助手回复：优先 JSON 合同 {reply, prompts:[...]}，
/// 兼容规范原格式 {tag, nl, characters} 与纯文本。
({String reply, List<AiPromptCard> cards}) parseAiReply(String raw) {
var text = raw.trim();
// 去掉 thinking 块（思维链规则要求先想后答，展示时只留结论）
text = text.replaceAll(
RegExp(r'<thinking>.*?</thinking>', dotAll: true), '').trim();
Map<String, dynamic>? obj;
final fenced = RegExp(r'```(?:json)?\s*(\{.*?\})\s*```', dotAll: true)
.firstMatch(text);
final candidates = <String>[
if (fenced!= null) fenced.group(1)!,
if (text.contains('{'))
text.substring(text.indexOf('{'), text.lastIndexOf('}') + 1),
];
for (final c in candidates) {
try {
final d = jsonDecode(c);
if (d is Map) {
obj = Map<String, dynamic>.from(d);
break;
}
} catch (_) {}
}
if (obj == null) return (reply: text, cards: const []);
final reply = (obj['reply']?? obj['message']?? '') as String;
final cards = <AiPromptCard>[];
final prompts = obj['prompts']?? obj['cards'];
if (prompts is List) {
for (final p in prompts) {
if (p is Map) cards.add(AiPromptCard.fromJson(p));
}
} else if (obj.containsKey('tag') || obj.containsKey('baseTag')) {
cards.add(AiPromptCard.fromJson(obj));
}
cards.removeWhere((c) => c.baseTag.trim().isEmpty && c.characters.isEmpty);
return (
reply: reply.trim().isEmpty && cards.isNotEmpty
? '已按规范写好 ${cards.length} 组提示词，点卡片填入或直接生成。'
: reply.trim(),
cards: cards,
);
}

String aiSystemPrompt({required bool useNl}) => '''
你是水苍玉的 NovelAI 提示词助手。用户用中文描述想要的画面，你按下面两套规则产出可直接生图的提示词：NAI 规范改进版（规则 1–32）与思维链改进版。


先在心里过一遍：事实与状态账本（角色永久事实/临时状态/单帧表情分开，临时状态不无故恢复默认）；角色清点（谁在场、原创还是同人、体型档位逐部位）；构图与镜头（景别含核心接触点、视角与视线一致）；强度档位（表情栈随强度只升不降）。每个判断一次定死，不自问自答、不预写 tag 串。想完再输出。


- 结构：一个 Base Prompt + 每位可见角色一个 Character Prompt。Base 只放人数、场景、构图、镜头、光影、氛围、共享互动；单个角色的外貌/服装/动作只进他自己的角色块。
- 角色 tag 以 girl/boy/other 开头（人数只在 Base）；同人角色首 tag 为 character name (copyright name) 不转义括号；原创不编作品名。
- 表情三层栈必填：主表情 + 眼睛状态 + 生理标签（blush/sweat/tears/drooling 等），只用真实 Danbooru 标签，不发明 gentle smile 一类短语；视线必选其一（looking at viewer/away/down/up/back、closed eyes 等）。
- 体型是固定事实不许缩水：丰满用 curvy, plump, huge breasts, gigantic breasts, huge ass, wide hips, thick thighs, narrow waist 叠加并加数字权重（日常 1.1–1.5 不是上限，极端比例 1.6–2.0，单部位峰值可更高）；同框多角色逐部位拉开相对差异，不套同一模板。
- 成熟女性锁：mature female + aged up + 唇妆/眼妆/面部年龄细节（lipstick, eyeshadow, eyelashes, frown 等真实标签），不许生成成少女；负面带 loli, child, young, round face, flat chest, small breasts, slim, toned 等刹车词。
- 权重 N::tags:: 由你主动加：核心身份/体型锁、易被稀释的特征、本帧强度峰值才加权；不嵌套、不给质量词/画师词加权（后端负责）、不全员一起抬。
- 动作与张力：共享动作进 Base，source#/target#/mutual# 标清谁对谁；冲击/抖动用 ass ripple（加权）+ bouncing ass + motion lines 等真实标签，不发明 ass jiggle/sweat flying；POV 亲密近景用 pov + close-up + foreshortening，不画用户全身。
- 生理细节密度随强度递增（至少两项，高强度三项以上）：sweat, steaming body, body blush, shiny skin, saliva trail, drooling, skindentation, trembling 等；服装状态按时间线推进不瞬移；流体/痕迹与阶段一致。
- 反模板：先从用户描述提取动作强度、情绪、关系、环境四个信号再选词；同一动作不同情绪必须换表情/视线/镜头/生理细节，不许老是同一套。身份锁（发色瞳色唇妆体型）保持不变，多样性只在表情、镜头、细节、服装状态。
- 镜头语言：一个画面一个镜头想法；from above 配 looking up/eye contact，from below 配 looking down；特写带 breast focus/ass focus/close-up 且含核心接触点。
${useNl? '- nl：Base 与每位角色各一段英文自然语言，与 tag 不冲突；极端比例用具体可量化的比例锚点按人定制，不套模板句；颜色特殊的乳晕/唇色等 tag 表达不了的细节放 nl。': '- 本次只要 tag，不要 nl。'}


只输出一个 JSON 对象，不要代码围栏外的任何文字：
{"reply":"给用户的中文简短说明（选了什么构图/表情/为什么）","prompts":[{"title":"这组的名字","baseTag":"Base 英文 tag 串","baseNl":"${useNl? 'Base 英文自然语言': ''}","negative":"负面 tag 串","characters":[{"name":"角色名","tag":"角色英文 tag 串","nl":"${useNl? '角色英文自然语言': ''}","uc":"该角色负面，可空"}]}]}
用户只闲聊或问问题时 prompts 给空数组，reply 正常回答。用户要多组就给多组（默认 1 组，要几组给几组，最多 4 组）。不要在 tag 里加画师名和质量词，除非用户明确要求。
''';

class AiAssistantClient {
HttpClient? _client;
void cancel() {
_client?.close(force: true);
_client = null;
}

static String normalizeBase(String raw) {
var b = raw.trim().replaceAll(RegExp(r'/+$'), '');
if (b.isNotEmpty &&!b.contains('://')) b = 'https://$b';
return b;
}

Future<List<String>> fetchModels(String base, String key) async {
final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
try {
final req = await client.getUrl(Uri.parse('${normalizeBase(base)}/models'));
if (key.isNotEmpty) {
req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
}
final resp = await req.close().timeout(const Duration(seconds: 30));
final body = await resp.transform(utf8.decoder).join();
if (resp.statusCode!= 200) {
throw Exception('拉取模型失败 HTTP ${resp.statusCode}');
}
final data = jsonDecode(body) as Map<String, dynamic>;
return [
for (final m in (data['data'] as List? ?? const []))
if (m is Map && m['id'] is String) m['id'] as String
];
} finally {
client.close(force: true);
}
}

Future<String> chat({
required String base,
required String key,
required String model,
required String thinking,
required List<Map<String, String>> messages,
}) async {
final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
_client = client;
try {
final req =
await client.postUrl(Uri.parse('${normalizeBase(base)}/chat/completions'));
req.headers.contentType = ContentType.json;
if (key.isNotEmpty) {
req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
}
final payload = <String, dynamic>{
'model': model,
'messages': messages,
'temperature': 0.8,
if (thinking!= 'off') 'reasoning_effort': thinking,
};
req.write(jsonEncode(payload));
var resp = await req.close().timeout(const Duration(minutes: 5));
var body = await resp.transform(utf8.decoder).join();
// 不支持思考参数的接口：去参数重试一次（学参考客户端的兼容做法）
if (resp.statusCode >= 400 && thinking!= 'off') {
payload.remove('reasoning_effort');
final req2 = await client
.postUrl(Uri.parse('${normalizeBase(base)}/chat/completions'));
req2.headers.contentType = ContentType.json;
if (key.isNotEmpty) {
req2.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
}
req2.write(jsonEncode(payload));
resp = await req2.close().timeout(const Duration(minutes: 5));
body = await resp.transform(utf8.decoder).join();
}
if (resp.statusCode!= 200) {
var msg = body;
try {
final d = jsonDecode(body);
msg = (d['error']?['message']?? body).toString();
} catch (_) {}
throw Exception('接口返回 HTTP ${resp.statusCode}：$msg');
}
final data = jsonDecode(body) as Map<String, dynamic>;
final choices = data['choices'] as List? ?? const [];
if (choices.isEmpty) throw Exception('接口没有返回内容');
final content = choices.first['message']?['content'];
if (content is String && content.trim().isNotEmpty) return content;
throw Exception('接口返回为空');
} finally {
client.close(force: true);
if (identical(_client, client)) _client = null;
}
}
}

class AiChatStore {
static const _keyName = 'ai_assistant_api_key';
final _secure = const FlutterSecureStorage();
List<AiConversation> conversations = [];
String activeId = '';

AiConversation get active => conversations.firstWhere(
(c) => c.id == activeId,
orElse: () => conversations.first,
);

Future<File> _file() async {
final dir = await getApplicationDocumentsDirectory();
return File('${dir.path}/ai_assistant.json');
}

Future<void> load() async {
try {
final f = await _file();
if (await f.exists()) {
final data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
conversations = [
for (final c in (data['conversations'] as List? ?? const []))
if (c is Map) AiConversation.fromJson(c)
];
activeId = (data['activeId']?? '') as String;
}
} catch (e) {
AppLog.instance.error('AI助手', '对话记录读取失败：$e');
}
if (conversations.isEmpty) {
conversations = [AiConversation(id: _newId())];
}
if (!conversations.any((c) => c.id == activeId)) {
activeId = conversations.first.id;
}
}

String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

AiConversation newConversation() {
final c = AiConversation(id: _newId());
conversations.insert(0, c);
activeId = c.id;
save();
return c;
}

Future<void> save() async {
try {
final f = await _file();
final tmp = File('${f.path}.tmp');
await tmp.writeAsString(
jsonEncode({
'activeId': activeId,
'conversations': [for (final c in conversations) c.toJson()],
}),
flush: true);
await tmp.rename(f.path);
} catch (e) {
AppLog.instance.error('AI助手', '对话记录保存失败：$e');
}
}

Future<String> readKey() async =>
(await _secure.read(key: _keyName))?? '';
Future<void> writeKey(String key) async {
if (key.trim().isEmpty) {
await _secure.delete(key: _keyName);
} else {
await _secure.write(key: _keyName, value: key.trim());
}
}
}

typedef AiApplyCallback = void Function(AiPromptCard card, bool generate);

class AiAssistantPage extends StatefulWidget {
final AiApplyCallback onApply;
const AiAssistantPage({super.key, required this.onApply});
@override
State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage> {
final _store = AiChatStore();
final _client = AiAssistantClient();
final _input = TextEditingController();
final _scroll = ScrollController();
bool _loading = true;
bool _busy = false;

AppSettings get _settings => SettingsStore.instance.settings;
bool get _configured =>
_settings.aiBaseUrl.trim().isNotEmpty &&
_settings.aiModel.trim().isNotEmpty;

@override
void initState() {
super.initState();
_store.load().then((_) {
if (mounted) {
setState(() => _loading = false);
_jumpBottom();
}
});
}

@override
void dispose() {
_client.cancel();
_input.dispose();
_scroll.dispose();
super.dispose();
}

void _jumpBottom() {
WidgetsBinding.instance.addPostFrameCallback((_) {
if (_scroll.hasClients) {
_scroll.jumpTo(_scroll.position.maxScrollExtent);
}
});
}

Future<void> _send() async {
final text = _input.text.trim();
if (text.isEmpty || _busy) return;
if (!_configured) {
_openConfig();
return;
}
final conv = _store.active;
setState(() {
conv.messages.add(AiMessage(role: 'user', text: text));
if (conv.title == '新对话') {
conv.title = text.length > 18? '${text.substring(0, 18)}…': text;
}
_input.clear();
_busy = true;
});
_store.save();
_jumpBottom();
try {
final key = await _store.readKey();
final history = conv.messages.length > 20
? conv.messages.sublist(conv.messages.length - 20)
: conv.messages;
final raw = await _client.chat(
base: _settings.aiBaseUrl,
key: key,
model: _settings.aiModel,
thinking: _settings.aiThinking,
messages: [
{'role': 'system', 'content': aiSystemPrompt(useNl: _settings.aiUseNl)},
if (conv.pinned.trim().isNotEmpty)
{'role': 'system', 'content': '用户钉住的长期设定（每轮都遵守）：\n${conv.pinned}'},
for (final m in history) {'role': m.role, 'content': m.text},
],
);
final parsed = parseAiReply(raw);
if (!mounted) return;
setState(() {
conv.messages.add(AiMessage(
role: 'assistant', text: parsed.reply, cards: parsed.cards));
_busy = false;
});
} catch (e) {
if (!mounted) return;
setState(() {
conv.messages.add(AiMessage(role: 'assistant', text: '出错了：$e'));
_busy = false;
});
}
_store.save();
_jumpBottom();
}

void _openConfig() {
final baseC = TextEditingController(text: _settings.aiBaseUrl);
final modelC = TextEditingController(text: _settings.aiModel);
final keyC = TextEditingController();
var thinking = _settings.aiThinking;
var useNl = _settings.aiUseNl;
var models = <String>[];
var fetching = false;
_store.readKey().then((k) => keyC.text = k);
showModalBottomSheet<void>(
context: context,
isScrollControlled: true,
backgroundColor: AppColors.cardSolid,
shape: const RoundedRectangleBorder(
borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
builder: (ctx) => StatefulBuilder(
builder: (ctx, setSheet) => SafeArea(
child: Padding(
padding: EdgeInsets.fromLTRB(
20, 16, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
child: SingleChildScrollView(
child: Column(
mainAxisSize: MainAxisSize.min,
crossAxisAlignment: CrossAxisAlignment.start,
children: [
Text('AI 助手接口',
style: TextStyle(
fontSize: 18,
fontWeight: FontWeight.w700,
color: AppColors.ink)),
const SizedBox(height: 6),
Text('OpenAI 兼容接口（你的网关或任意中转）。密钥只存本机安全存储。',
style: TextStyle(fontSize: 12.5, color: AppColors.ink2)),
const SizedBox(height: 14),
TextField(
controller: baseC,
decoration: const InputDecoration(
labelText: 'Base URL',
hintText: 'https://…/v1',
border: OutlineInputBorder()),
),
const SizedBox(height: 12),
TextField(
controller: keyC,
obscureText: true,
decoration: const InputDecoration(
labelText: 'API Key', border: OutlineInputBorder()),
),
const SizedBox(height: 12),
Row(children: [
Expanded(
child: TextField(
controller: modelC,
decoration: const InputDecoration(
labelText: '模型名', border: OutlineInputBorder()),
),
),
const SizedBox(width: 10),
FilledButton(
style:
FilledButton.styleFrom(backgroundColor: AppColors.blue),
onPressed: fetching
? null
: () async {
setSheet(() => fetching = true);
try {
models = await _client.fetchModels(
baseC.text, keyC.text.trim());
} catch (e) {
if (ctx.mounted) {
ScaffoldMessenger.of(ctx).showSnackBar(
SnackBar(content: Text('$e')));
}
}
if (ctx.mounted) setSheet(() => fetching = false);
},
child: Text(fetching? '拉取中…': '拉取模型'),
),
]),
if (models.isNotEmpty)...[
const SizedBox(height: 10),
Wrap(spacing: 8, runSpacing: 8, children: [
for (final m in models.take(30))
ChoiceChip(
label: Text(m, style: const TextStyle(fontSize: 12)),
selected: modelC.text == m,
onSelected: (_) => setSheet(() => modelC.text = m),
),
]),
],
const SizedBox(height: 14),
Text('思考强度',
style: TextStyle(fontSize: 13, color: AppColors.ink2)),
const SizedBox(height: 6),
Wrap(spacing: 8, children: [
for (final t in const [
('off', '关'),
('low', '低'),
('medium', '中'),
('high', '高'),
])
ChoiceChip(
label: Text(t.$2),
selected: thinking == t.$1,
onSelected: (_) => setSheet(() => thinking = t.$1),
),
]),
SwitchListTile(
contentPadding: EdgeInsets.zero,
title: const Text('附带自然语言（nl）'),
subtitle: const Text('关掉则只要 tag'),
value: useNl,
onChanged: (v) => setSheet(() => useNl = v),
),
const SizedBox(height: 8),
SizedBox(
width: double.infinity,
child: FilledButton(
style:
FilledButton.styleFrom(backgroundColor: AppColors.blue),
onPressed: () async {
_settings.aiBaseUrl =
AiAssistantClient.normalizeBase(baseC.text);
_settings.aiModel = modelC.text.trim();
_settings.aiThinking = thinking;
_settings.aiUseNl = useNl;
await SettingsStore.instance.save();
await _store.writeKey(keyC.text);
if (ctx.mounted) Navigator.pop(ctx);
if (mounted) setState(() {});
},
child: const Text('保存'),
),
),
],
),
),
),
),
),
);
}

void _openConversations() {
showModalBottomSheet<void>(
context: context,
backgroundColor: AppColors.cardSolid,
shape: const RoundedRectangleBorder(
borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
builder: (ctx) => SafeArea(
child: Column(mainAxisSize: MainAxisSize.min, children: [
ListTile(
leading: Icon(Icons.add, color: AppColors.blue),
title: const Text('新建对话'),
subtitle: const Text('每个窗口清单严格隔离'),
onTap: () {
Navigator.pop(ctx);
setState(() => _store.newConversation());
},
),
const Divider(height: 1),
Flexible(
child: ListView(
shrinkWrap: true,
children: [
for (final c in _store.conversations)
ListTile(
leading: Icon(
c.id == _store.activeId
? Icons.chat_bubble
: Icons.chat_bubble_outline,
color: AppColors.blue),
title: Text(c.title,
maxLines: 1, overflow: TextOverflow.ellipsis),
subtitle: Text('${c.messages.length} 条'),
trailing: IconButton(
icon: const Icon(Icons.delete_outline),
onPressed: () {
setState(() {
_store.conversations.remove(c);
if (_store.conversations.isEmpty) {
_store.conversations
.add(AiConversation(id: _store._newId()));
}
if (!_store.conversations
.any((e) => e.id == _store.activeId)) {
_store.activeId = _store.conversations.first.id;
}
});
_store.save();
Navigator.pop(ctx);
},
),
onTap: () {
Navigator.pop(ctx);
setState(() => _store.activeId = c.id);
_store.save();
_jumpBottom();
},
),
],
),
),
]),
),
);
}

void _openPinned() {
final c = TextEditingController(text: _store.active.pinned);
showDialog<void>(
context: context,
builder: (ctx) => AlertDialog(
title: const Text('钉住的设定'),
content: TextField(
controller: c,
maxLines: 6,
decoration: const InputDecoration(
hintText: '角色档案、固定画师串、偏好……每轮对话都会带上',
border: OutlineInputBorder()),
),
actions: [
TextButton(
onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
FilledButton(
style: FilledButton.styleFrom(backgroundColor: AppColors.blue),
onPressed: () {
setState(() => _store.active.pinned = c.text.trim());
_store.save();
Navigator.pop(ctx);
},
child: const Text('保存'),
),
],
),
);
}

Widget _card(AiPromptCard card) {
return Container(
margin: const EdgeInsets.only(top: 10),
padding: const EdgeInsets.all(14),
decoration: BoxDecoration(
color: AppColors.fill,
borderRadius: BorderRadius.circular(16),
border: Border.all(color: AppColors.line),
),
child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
if (card.title.isNotEmpty)
Text(card.title,
style: TextStyle(
fontSize: 14,
fontWeight: FontWeight.w700,
color: AppColors.ink)),
const SizedBox(height: 6),
SelectableText(card.fillPrompt,
style: TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.ink)),
for (final ch in card.characters)...[
const SizedBox(height: 8),
Text(ch.name.isEmpty? '角色': ch.name,
style: TextStyle(
fontSize: 12,
fontWeight: FontWeight.w600,
color: AppColors.blue)),
SelectableText(
[ch.tag, if (_settings.aiUseNl) ch.nl]
.where((e) => e.trim().isNotEmpty)
.join(', '),
style:
TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.ink)),
],
if (card.negative.trim().isNotEmpty)...[
const SizedBox(height: 8),
Text('负面',
style: TextStyle(
fontSize: 12,
fontWeight: FontWeight.w600,
color: AppColors.red)),
SelectableText(card.negative,
style:
TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.ink2)),
],
const SizedBox(height: 12),
Row(children: [
Expanded(
child: OutlinedButton(
onPressed: () {
widget.onApply(card, false);
Navigator.pop(context);
},
child: const Text('填入提示词'),
),
),
const SizedBox(width: 10),
Expanded(
child: FilledButton(
style: FilledButton.styleFrom(backgroundColor: AppColors.blue),
onPressed: () {
widget.onApply(card, true);
Navigator.pop(context);
},
child: const Text('填入并生成'),
),
),
IconButton(
icon: const Icon(Icons.copy_outlined),
tooltip: '复制',
onPressed: () {
Clipboard.setData(ClipboardData(
text: [
card.fillPrompt,
for (final ch in card.characters) ch.tag,
if (card.negative.isNotEmpty) 'UC: ${card.negative}',
].join('\n')));
ScaffoldMessenger.of(context)
.showSnackBar(const SnackBar(content: Text('已复制')));
},
),
]),
]),
);
}

@override
Widget build(BuildContext context) {
final conv = _loading? null: _store.active;
return Scaffold(
backgroundColor: AppColors.bg,
appBar: AppBar(
backgroundColor: AppColors.bg,
foregroundColor: AppColors.ink,
elevation: 0,
title: Text(conv?.title?? 'AI 助手',
maxLines: 1, overflow: TextOverflow.ellipsis),
actions: [
IconButton(
icon: const Icon(Icons.push_pin_outlined),
tooltip: '钉住的设定',
onPressed: _loading? null: _openPinned),
IconButton(
icon: const Icon(Icons.forum_outlined),
tooltip: '对话列表',
onPressed: _loading? null: _openConversations),
IconButton(
icon: const Icon(Icons.settings_outlined),
tooltip: '接口与模型',
onPressed: _openConfig),
],
),
body: _loading
? const Center(child: CircularProgressIndicator())
: Column(children: [
if (!_configured)
MaterialBanner(
content: const Text('还没配置接口：填你的网关 Base URL、Key 和模型就能对话写提示词。'),
actions: [
TextButton(onPressed: _openConfig, child: const Text('去配置')),
],
),
Expanded(
child: conv!.messages.isEmpty
? Center(
child: Padding(
padding: const EdgeInsets.all(32),
child: Text(
'描述你想要的画面，我按 NAI 规范+思维链写成提示词卡片。\n比如：凌霜在宗门大殿，冷脸被弄到失神，给我两组不同构图。',
textAlign: TextAlign.center,
style: TextStyle(
fontSize: 14, height: 1.6, color: AppColors.ink2),
),
),
)
: ListView.builder(
controller: _scroll,
padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
itemCount: conv.messages.length + (_busy? 1: 0),
itemBuilder: (ctx, i) {
if (i == conv.messages.length) {
return Padding(
padding: const EdgeInsets.symmetric(vertical: 12),
child: Row(children: [
SizedBox(
width: 16,
height: 16,
child: CircularProgressIndicator(
strokeWidth: 2, color: AppColors.blue),
),
const SizedBox(width: 10),
Text('思考中…',
style: TextStyle(color: AppColors.ink2)),
const Spacer(),
TextButton(
onPressed: () {
_client.cancel();
setState(() => _busy = false);
},
child: const Text('停止'),
),
]),
);
}
final m = conv.messages[i];
final mine = m.role == 'user';
return Align(
alignment: mine
? Alignment.centerRight
: Alignment.centerLeft,
child: Container(
constraints: BoxConstraints(
maxWidth:
MediaQuery.of(ctx).size.width * 0.92),
margin: const EdgeInsets.only(bottom: 12),
padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
decoration: BoxDecoration(
color: mine
? AppColors.blue.withOpacity(0.12)
: AppColors.cardSolid,
borderRadius: BorderRadius.circular(18),
border: Border.all(color: AppColors.line),
),
child: Column(
crossAxisAlignment: CrossAxisAlignment.start,
children: [
SelectableText(m.text,
style: TextStyle(
fontSize: 14,
height: 1.5,
color: AppColors.ink)),
for (final card in m.cards) _card(card),
]),
),
);
},
),
),
SafeArea(
top: false,
child: Padding(
padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
Expanded(
child: TextField(
controller: _input,
minLines: 1,
maxLines: 5,
decoration: InputDecoration(
hintText: '描述画面，或让它改上一组…',
filled: true,
fillColor: AppColors.fill,
border: OutlineInputBorder(
borderRadius: BorderRadius.circular(20),
borderSide: BorderSide.none,
),
contentPadding: const EdgeInsets.symmetric(
horizontal: 16, vertical: 12),
),
),
),
const SizedBox(width: 10),
FilledButton(
style: FilledButton.styleFrom(
backgroundColor: AppColors.blue,
shape: const CircleBorder(),
padding: const EdgeInsets.all(14),
),
onPressed: _busy? null: _send,
child: const Icon(Icons.arrow_upward, size: 20),
),
]),
),
),
]),
);
}
}
