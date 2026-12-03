# 第三方声明

- 土豆皮（Tudoupi）内置的 [libmpv_napi](libmpv_napi) 播放器模块来自 [YourPipe](https://github.com/Ember5843/YourPipe)（MIT 许可，许可证见 [LICENSE](libmpv_napi/LICENSE)），其中包含 HarmonyOS arm64 的 libmpv（`libmpv_napi/src/main/cpp/mpv-sdk/libmpv.so.2`）、FFmpeg 静态库（`ffmpeg-sdk`）及原生桥接代码。
- 土豆皮的部分功能性代码参考并移植自 [YourPipe](https://github.com/Ember5843/YourPipe) 的实现。
- 设置中的外观、语言和关于图标来自 [Lucide](https://lucide.dev/)，许可见 [Lucide LICENSE](licenses/lucide.txt)。
- YouTube 和 YouTube Premium 字标归各自权利人所有，适用其各自的权利和许可。

## 0.6.99 播放器源码状态

土豆皮的播放器桥接代码在 [libmpv_napi](libmpv_napi)，源自 [YourPipe 0.7.2 的固定提交](https://github.com/Ember5843/YourPipe/tree/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/libmpv_napi)，其中公开了 YourPipe 的桥接代码、头文件、许可证和二进制。

该二进制内嵌版本为 `mpv v0.41.0-dev-g48c985526-dirty` 和 `FFmpeg n8.0-1-g1349506`。[YourPipe 的构建说明](https://github.com/Ember5843/YourPipe/blob/9316fac18d0797bb4b9159fdfef3dd5fa42e4e28/libmpv_napi/AGENTS.md#4-native-binary-pipeline-out-of-tree-in-wsl)记录了 WSL 构建流程和播放器补丁的用途。可查阅 [HarmonyOS 构建脚本](https://github.com/mpv-ohos/libmpv-ohos-build)、[mpv 分支](https://github.com/ErBWs/mpv)和 [FFmpeg 分支](https://code.ffmpeg.org/ErBWs/FFmpeg)。这个发布版本对应的完整源码树和本地补丁目前尚未找到。

### 二进制核对

从 Qtube 0.6.99 GitHub Release 的 HAP 解出 `libs/arm64-v8a/libqtube_mpv.so`，并用鸿蒙 SDK 的 `llvm-strip --strip-all` 处理 YourPipe 0.7.2 所带库。处理后的文件与 HAP 中的库逐字节一致。

| 文件 | SHA-256 |
| --- | --- |
| YourPipe 提供的 `libmpv.so.2` | `6d2ebf1cf4e80df7b8afcaf47338e2efd5448a9a4aae254eb51bf856fcc7adee` |
| Qtube HAP 中的 `libqtube_mpv.so` | `e6d184d3ca7ac04be3b365c70f4c3d1db869d6d4fa800312839650bed3b776a3` |

YourPipe 的[较早一次重编译记录](https://github.com/Ember5843/YourPipe/commit/58d74467bb14f81ed644fed59388392ba65fe4cf)提到 `feat/demux-dash`、源码树 `c8ed44c237` 和 WSL 中的 `scripts/mpv.sh build`。0.7.2 所用二进制随后在 [79384e4](https://github.com/Ember5843/YourPipe/commit/79384e4685647fd63fffea0165531fa481a33226) 更新。核对源码时需取得该次构建实际使用的 mpv 与 FFmpeg 文件、未提交补丁、构建脚本及静态链接依赖的版本与补丁清单。
