# NovelAI 客户端（Flutter 实机测试版）

Xie 自研 NovelAI 第三方客户端。浅色苹果风、全蓝无绿色、实用优先。

## v0.3.0 包含
- 创作页：顶部胶囊（模型 / V5 额度 / Anlas）、底部操作台、左下流体功能入口、种子锁定、历史圆点
- 设置内录入 NovelAI Persistent API Token（flutter_secure_storage 本机安全存储，不进源码）
- 真实生成：image.novelai.net，V5 Full / V4.5 Full，Steps 23 / CFG 5 / Euler Ancestral 默认
- 图生图：相册/画廊选参考图，强度/噪声，Anlas 费用预览，结果带图生图标记
- 精确参考：V5 四类型（角色/风格/角色与风格/服装）、强度 0-5、优先同款服装、每张 5 Anlas、上限 8；V4.5 强度 0-1 + 保真度
- 灵感图库：Danbooru/Gelbooru 全屏浏览、tag 搜索补全、分级筛选、详情标签分组+中文翻译、复制提示词（元数据默认不复制）、一键生图、发送图生图/精确参考；设置里双账号登录与收藏云同步（失败本地排队）
- 智能补全：内置精简词库开箱可用；设置下载 ffdkj 完整对照表 tag.sqlite（约 25MB，每日更新，ETag 检查更新）后查 SQLite
- 历史统计：本地记录每次生成，7/30/全部、趋势柱状、模型/功能分布
- 订阅查询：Anlas、V5 常规剩余额度 + 额外额度；生成图本地保存、画廊、详情复用

- 超分：RealSR 本地引擎（jniLibs arm64，v3-anime x2/x3/x4、anime x4、general x4），
  副本默认擦除元数据（含 Stealth 隐写）进画廊超分区，原图保留元数据
- 局部重绘：涂抹蒙版编辑器（画笔/橡皮/撤销），infill API，V5 与精确参考不兼容提示
- 长按拖动 scrub + 预览气泡：页签/分类/来源/统计范围/历史圆点（16px/张、端点橡皮筋）

## 占位（后续阶段）
- 法典（版权限制，用户自行下载）、多账号、目录批量超分

## 原生二进制说明
RealSR 引擎二进制与模型以 xz+base64 分块存放在 native-blobs/（连接器无法直推二进制），
workflow 构建时解码还原到 jniLibs/assets。清单与校验见 native-blobs/MANIFEST.md。

## 构建
GitHub Actions：workflow 生成 Android 脚手架后注入 lib/、pubspec.yaml、android-overlay/ 并解码 native-blobs/，
`flutter build apk --release`（debug 签名，可直接安装实机测试）。
