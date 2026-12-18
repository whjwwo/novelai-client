# 水苍玉 · Shuicangyu

> 以水为墨，以玉为心。

**水苍玉** 是一款为 NovelAI 打造的第三方 Android 客户端（Flutter），浅色、克制、实用优先。
它把「看着效果图改提示词」放在第一位：完整大图常驻、提示词原文编辑、生成凝聚预览，
再配上一位会说话的看板娘陪你慢慢把想法画出来。

<p align="center">
  <img src="docs/mascot.jpg" width="420" alt="水苍玉看板娘设定图">
</p>

## 截图

| 主页生图 | 提示词页 | 画廊 |
|---|---|---|
| <img src="docs/screenshots/home.jpg" width="260"> | <img src="docs/screenshots/prompt.jpg" width="260"> | <img src="docs/screenshots/gallery.jpg" width="260"> |

## 功能

### 生成
- **文生图**：V5 Full / V5 Curated / V4.5 Full / V4.5 Curated，流式生成预览（中间帧逐步清晰）、凝聚动画、生成费用与 V5 额度 / Anlas 实时显示
- **图生图**：参考图强度 / 噪声调节
- **精确参考**：V5 四类型（角色 / 风格 / 角色与风格 / 服装）、强度 0–5、优先同款服装；V4.5 强度 + 保真度
- **局部重绘**：涂抹蒙版编辑器（画笔 / 橡皮 / 撤销）
- **批量生成**：严格顺序单图、间隔执行、费用先确认
- **后台生成**：前台服务保活，切后台 / 锁屏不中断，完成发带缩略图的手机通知
- 官方质量预设正面 / 负面 UC 分开选择，参数全部记忆（模型 / 尺寸 / 步数 / CFG / 采样器 / 质量预设）

### 提示词
- 正面 / 负面 / 角色 / 参数四页签，原文编辑 + 权重高亮，打开时效果图缩为右上悬浮预览
- **智能补全**：中文 / 拼音 / 英文补全，分类筛选（全部 / 角色 / 画师 / 版权 / 常规 / 元数据），逗号分词不误弹
- **固定标签**：框选一段固定为浅粉标记，灵感图库一键填入不覆盖，可拖动重排
- **画师测试**：框选画师替换位，图库「测这个画师」一键填入、生成后一键返回原位置；画师托盘攒画师同种子逐个对比
- 画师名粘连检测、提示词预设库、多账号切换

### 灵感图库
- Danbooru / Gelbooru 双源浏览：tag 搜索（Danbooru 免费账户两标签规则提示）、分级筛选、随机刷图、顶部自动折叠
- 详情标签分组 + 中文翻译，复制提示词（元数据默认不复制）、一键生图、发送图生图 / 精确参考
- 双站账号登录与收藏云同步（拉取 + 推送合并），一键在浏览器打开原作

### 超分与擦除
- **RealSR 本地超分引擎**（arm64）：Real-ESRGANv3-anime x2/x3/x4、Real-ESRGAN-anime x4、RealeSR-general-v3 x4
- 超分副本默认**擦除元数据**（正面、负面、EXIF、Stealth 隐写全擦），原图保留；擦后自动检测验证，残留可一键重试
- 可自定义擦除后正面 / 负面显示内容；生图完自动超分 / 自动超分并擦除；超分前后拖线对比

### 其他
- 画廊：全部 / 收藏 / 超分、搜索、筛选、详情复用 / 再生成、导入图片解析 NovelAI 元数据
- 历史生图统计、账户额度与回满预计、日志查看与导出（方便反馈问题）
- **看板娘水苍玉**：启动页、空状态、关于页，右下 Q 版小人六状态动画 + 水滴凝聚对话气泡，每句台词配专属动作（设置可关）
- 高刷新率、氛围色随图呼吸、无绿色、流畅优先（无实时毛玻璃）

## 安装

1. 到 [Releases](https://github.com/whjwwo/novelai-client/releases) 下载最新 APK（arm64，Android 8.0+）。
2. 直接安装；后续版本可覆盖更新，数据保留（固定签名）。
3. 首次打开在设置里填入你的 NovelAI Persistent API Token。

## Token 获取

1. 登录 [NovelAI 官网](https://novelai.net)，进入账户设置（Account Settings）。
2. 找到 **Persistent API Token**，生成并复制。
3. 回到水苍玉 → 设置 → 填入 Token 保存。Token 只存本机安全存储，不进源码、不上传任何第三方。

> 本客户端需要你自备 NovelAI 订阅（Opus 等），生成消耗你自己账户的额度 / Anlas。

## 构建

GitHub Actions 构建：workflow 生成 Android 脚手架后注入 `lib/`、`pubspec.yaml`、`android-overlay/`，
并解码分块存放的原生二进制（`native-blobs/`）、图标（`icon-blobs/`）、看板娘素材（`mascot-blobs/`），
`flutter build apk --release`。本地构建同理需先还原这些分块文件（见 `tools/` 与各 blobs 目录清单）。

## 数据来源与致谢

标签与词典数据**不随仓库分发**，由用户在 App 设置内自行下载 / 更新，各自遵循原项目协议：

- [amenorira/danbooru-tags-data-zh](https://github.com/amenorira/danbooru-tags-data-zh) — 中文标签库（翻译 / 别名 / 备注）
- [ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table](https://github.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table) — 中英对照表（MIT）
- [mozillazg/pinyin-data](https://github.com/mozillazg/pinyin-data) — 拼音数据
- [skywind3000/ECDICT](https://github.com/skywind3000/ECDICT) — 英汉词典（替补释义）
- AgIzT NovelAI-Tag 法典 — 用户自行导入，数据版权归原作者，本仓库不内置不分发

第三方组件（各自协议）：Flutter（BSD-3）、RealSR / ncnn / Real-ESRGAN 模型与 ImageMagick 等原生二进制、
Danbooru / Gelbooru 公开接口。看板娘与图标为本项目原创设计。

## 免责声明

- 本项目是**非官方**第三方客户端，与 NovelAI / Anlatan 无隶属关系；NovelAI 是其各自所有者的商标。
- 使用本客户端生成内容须遵守 NovelAI 服务条款与当地法律法规；账号与额度风险由使用者自行承担。
- 本软件按「现状」提供，不作任何明示或暗示担保（见 LICENSE）。

## 开源协议

本项目源码以 [MIT License](LICENSE) 开源。第三方组件与数据遵循各自协议（见上）。
