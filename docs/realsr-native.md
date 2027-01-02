# RealSR 超分原生层说明

引擎来自 Xie 独立分支 APK（RealSR-NCNN-Android-GUI 1.13.4 分支版）的
`assets/realsr/`，只取该 APK 本身的资产，不探寻上游。擦除管线移植 Xie 的
MetadataStripper 设计。

## 文件清单

仓库内（文本，可直接推送）：

| 路径 | 说明 |
|---|---|
| `android-overlay/android/app/src/main/kotlin/com/xie/novelai_client/MainActivity.kt` | 完整替换脚手架 MainActivity，注册通道 |
| `android-overlay/android/app/src/main/kotlin/com/xie/novelai_client/RealsrEngine.kt` | 超分引擎 + 擦除管线 + 验证 |
| `native-blobs/blob-01..04.b64` + `manifest.json` | 二进制 xz+base64 分块（17 个文件，逐个 sha256 校验） |
| `tools/decode_native_blobs.py` | CI 还原脚本：`python3 tools/decode_native_blobs.py build_app` |
| `.github/workflows/build-novelai.yml` | 唯一构建 workflow（docs/build-workflow.yml 只是指针） |

二进制不直接进仓库，CI 还原到 build_app 的对应位置（本地 overlay 里也放了一份
同样的文件便于对照，推送时排除）：

| 还原目标 | 来源 | 大小 | sha256 前8 |
|---|---|---:|---|
| `jniLibs/arm64-v8a/librealsr.so` | realsr-ncnn 改名（ARM64 PIE） | 7,835,384 | d74e2ff5 |
| `jniLibs/arm64-v8a/libmagick.so` | magick 改名（ImageMagick 7.1.1） | 8,147,032 | 0bbc9670 |
| `jniLibs/arm64-v8a/libncnn.so` | 原名 | 11,062,000 | 87d150e7 |
| `jniLibs/arm64-v8a/libc++_shared.so` | 原名 | 1,794,776 | f9992c4b |
| `jniLibs/arm64-v8a/libomp.so` | 原名 | 1,229,304 | da75dcbe |
| `assets/realsr/models-Real-ESRGAN-anime/x4.{param,bin}` | 模型 | 30,290 + 8,943,500 | 2b8fb6e0 / fe01c269 |
| `assets/realsr/models-Real-ESRGANv3-anime/x{2,3,4}.{param,bin}` | 模型 | 每档 ~1,250,541 | 见 manifest |
| `assets/realsr/models-RealeSR-general-v3/x4.{param,bin}` | 模型 | 8,348 + 2,435,272 | 59d9422b / 01450f4a |
| `assets/realsr/{colors,delegates}.xml` | magick 配置 | 1,411 + 10,063 | 37b986dc / d5ae6608 |

依赖关系（readelf NEEDED 实测）：realsr-ncnn → libncnn.so + 系统库；
magick → libc++_shared.so + libomp.so + 系统库。资产集内依赖齐全，
不需要额外 .so。

## 运行机制

原分支 targetSdk 28，能从可写目录 exec ELF；本客户端 targetSdk 高，受 W^X
限制，只能把引擎改名 `lib*.so` 放 jniLibs，靠 Manifest
`android:extractNativeLibs="true"` + Gradle `packaging.jniLibs.useLegacyPackaging=true`
在安装时解压到 `nativeLibraryDir` 再 exec。依赖库同目录，
`LD_LIBRARY_PATH=nativeLibraryDir`。模型与 magick 配置不需要执行权限，
走 Flutter assets（APK 内路径 `flutter_assets/assets/realsr/…`），
首次使用释放到 `filesDir/realsr/`（带版本标记文件，之后跳过）。

pubspec 已声明 assets（workflow 补丁为兜底）：
Flutter 目录型 asset 不含子目录，所以 `assets/realsr/` 与三个 `models-*/`
各声明一行。

## 通道协议

### MethodChannel `novelai_client/realsr`

`isSupported() -> Boolean`
: 设备含 arm64-v8a 且 `nativeLibraryDir/librealsr.so` 存在。

`upscale(Map args) -> Map`（异步，单任务串行，忙时报 `BUSY`）

| 参数 | 类型 | 说明 |
|---|---|---|
| `inputPath` | String | 输入图绝对路径 |
| `outputPath` | String | 输出 PNG 绝对路径（父目录自动建） |
| `modelDirName` | String | `models-Real-ESRGAN-anime` / `models-Real-ESRGANv3-anime` / `models-RealeSR-general-v3` |
| `modelDirPath` | String? | 可选下载模型目录绝对路径（须在 filesDir 内），给了则优先于内置目录；beta.14 起 IllustrationJaNai/NomosUni/x4plus 首次使用下载到文档目录 |
| `scale` | Int | 2/3/4；模型不提供的档位报 `MODEL_MISSING`（如 anime 只有 x4） |
| `stripMetadata` | Boolean | 默认 true；false 时直接拷贝推理结果 |
| `deepAntiWatermark` | Boolean | 默认 false；微裁剪重采样 + ±1 抖动 |

返回 Map：`outputPath:String, width:Int, height:Int, stripped:Boolean,
verifyReport:String`。`stripped=true` 表示擦除管线跑完且回读验证干净
（无禁用块、无 Stealth 头）。

错误码（PlatformException）：`BAD_ARGS` / `BUSY` / `UNSUPPORTED` /
`ASSETS_MISSING` / `MODEL_MISSING` / `EXEC_FAILED` / `ENGINE_FAILED`
（带引擎日志尾部 40 行）/ `CANCELLED` / `STRIP_FAILED` / `OOM` / `INTERNAL`。

`cancel() -> Boolean`
: 销毁当前进程（推理或 magick，3 秒宽限后强杀），返回是否有进程被销毁。擦除阶段逐行带检查取消标志。推理超时 10 分钟报 `TIMEOUT`；输出超上限报 `TOO_LARGE`；失败/取消清理半成品输出。

### EventChannel `novelai_client/realsr_progress`

推送 Map：`stage:String`（`准备`/`推理`/`擦除`/`验证`/`完成`）、
`percent:Double`（0–1，-1 表示未知；Dart 兼容旧 0–100）、`message:String`。
推理百分比从引擎 stdout 的 `xx%` 行解析；引擎不输出百分比时保持 -1，
UI 应显示不确定进度。

## 擦除管线（stripMetadata=true）

1. **PNG 禁用块剔除**：纯字节解析重写，剔除 tEXt/iTXt/zTXt/eXIf/tIME/iCCP
   等非像素块（tRNS 是透明度数据，不剔除）。
2. **Stealth 检测**：前 8192 像素 alpha LSB 按 MSB/LSB 两种拼法查
   `NovelAI/Stealth` 等隐写头；同时判断真透明（minAlpha < 250）。
3. **像素擦洗**：无真透明时 alpha 全置 255，真透明时 alpha LSB 随机化；
   RGB 最低位随机化，破坏 LSB 隐写。按 256 行行带分块处理压内存。
4. **深度去水印**（可选）：微裁剪 1px 缩放回原尺寸 + 每通道 ±1 伪随机抖动。
5. **重新编码 PNG** 写入 outputPath（Bitmap 编码不写文本/EXIF 块）。
6. **magick 第二道**：`libmagick.so <in> -strip <out>`，
   `MAGICK_CONFIGURE_PATH=filesDir/realsr`。失败/超时（180s）不阻断，
   保留原生结果并记入报告；magick 输出再过一遍块剔除兜底（防 tIME）。
7. **回读验证**：列 PNG 块查禁用块残留，区域解码顶部条带查 Stealth 头，
   生成 `verifyReport` 文本。

原生部分（1–5、7）不依赖 magick，magick 挂掉擦除仍然独立工作。

## 构建注入（workflow 要点）

push `main` 与 `novelai-client-build` 均触发。顺序：`flutter create` 脚手架 →
拷贝 pubspec/lib → `cp -r android-overlay/android/. build_app/android/` 覆盖 →
`python3 tools/decode_native_blobs.py build_app` 还原二进制 →
python 补丁（Manifest: INTERNET/label/extractNativeLibs；pubspec: assets 声明；
Gradle .kts/.groovy 双兼容: useLegacyPackaging + abiFilters arm64-v8a，
已有配置不覆盖、冲突打警告）→ `flutter build apk --release` →
artifact `NovelAI-Client-apk`。

## 待实机验证点

1. **nativeLibraryDir exec**：extractNativeLibs + useLegacyPackaging 是否真的
   让 librealsr.so/libmagick.so 落地为可执行文件（部分厂商 ROM/安装方式
   如分包安装可能仍走 mmap）。先调 `isSupported()`，再跑一张小图看
   `EXEC_FAILED`/`ENGINE_FAILED` 日志尾部。
2. **Vulkan/OpenCL 可用性**：libncnn 可能尝试 Vulkan GPU 推理。原分支
   Manifest 声明了 `uses-library libOpenCL.so/libGLES_mali.so`，本版未加；
   若引擎日志报 GPU/OpenCL 相关错误或直接崩溃，先看是回退 CPU 还是硬失败，
   必要时补 `<uses-library android:name="libOpenCL.so" android:required="false"/>`
   或找引擎的 CPU 模式开关。不同 GPU 厂商（Mali/Adreno）表现可能不同。
3. **tile/线程参数**：原分支设置有 tile/线程选项，但二进制字符串里确认不了
   确切旗标名，当前只传 `-i/-o/-m/-s` 靠引擎默认（tile 自动）。实机可用
   `librealsr.so -h`（或无参运行）看 usage，确认后加 `-t`（大图防 OOM/提速）
   与线程数。猜错旗标会让引擎直接退出，所以没猜。
4. **magick 依赖与配置**：NEEDED 实测只有 libc++_shared/libomp + 系统库，
   资产齐全；但 delegates.xml 可能引用外部 delegate 程序（不存在会报错），
   `-strip` 本身不该触发。验证 magick 第二道在 verifyReport 里是"成功"
   还是失败原因；失败也不影响原生擦除结论。
5. **进度输出格式**：引擎是否真的逐行输出 `xx%` 未验证；若只有阶段日志，
   percent 全程 -1，UI 按不确定进度处理即可，或实机抓日志后补解析规则。
6. **大图内存**：擦除管线全图解码 ARGB_8888（4096²≈64MB）+ 行带缓冲；
   x4 超分大图在低内存机上可能 OOM（已报 `OOM` 错误码）。若实机触发，
   改 BitmapRegionDecoder 分块解码 + 流式 PNG 编码。
7. **模型释放耗时**：首次释放约 15MB 模型到 filesDir，在"准备"阶段同步完成，
   UI 注意别误判卡死。
8. **APK 体积**：二进制+模型约 45MB 未压缩，abiFilters 只留 arm64 后
   APK 预计 40MB 级，确认可接受。
