# native-blobs 清单

RealSR 引擎二进制与模型（来自 Xie 独立分支 APK 解包资产）以 xz+base64
分块文本存放，CI 构建时由 tools/decode_native_blobs.py 还原并校验 sha256。
还原目标：jniLibs/arm64-v8a/librealsr.so、libmagick.so、libncnn.so、
libc++_shared.so、libomp.so；assets/realsr/ 下 colors.xml、delegates.xml
与 models-Real-ESRGAN-anime / models-Real-ESRGANv3-anime /
models-RealeSR-general-v3 模型文件。各文件大小与 sha256 见 manifest.json。
原始总大小 45,248,907 字节，xz 后 18,751,736，base64 后 25,002,316。
