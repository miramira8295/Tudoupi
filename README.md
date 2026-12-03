# 土豆皮（Tudoupi）

<img src="AppScope/resources/base/media/tudoupi_icon.png" alt="土豆皮图标" width="96">

土豆皮（Tudoupi）是为 HarmonyOS 打造的开源第三方视频客户端。用 ArkUI 浏览推荐、订阅、频道和分层评论，观看支持手势切换的 Shorts，或在鸿蒙画中画中继续播放。视频可从上次的位置继续，已下载的内容可在「我的」中找到。土豆皮支持浅色、深色和跟随系统外观，并提供 14 种界面语言。

土豆皮基于开源项目 [Qtube](https://github.com/llnode/Qtube) 的源代码，经过修改和功能添加形成，是 YouTube 的第三方软件。部分功能性代码参考了 [YourPipe](https://github.com/Ember5843/YourPipe) 的实现。

## 实现

- ArkUI 渲染首页、频道、视频详情、订阅和个人页面。ArkWeb 提供页面数据与会话，本地 SQLite 缓存可复用的视频和评论数据。
- 播放器将 libmpv 接入 HarmonyOS XComponent，支持画质选择、后台播放、系统媒体控件和画中画。可选清晰度取决于视频源。
- ArkWeb 登录会话、播放进度和下载记录保存在设备上。应用会连接上游视频服务及其相关站点以获取内容。

## 构建

使用支持 HarmonyOS SDK 26.0.0 的 DevEco Studio 或 HarmonyOS Command Line Tools。当前原生播放器依赖面向 arm64-v8a。

在项目根目录运行：

```sh
./tools/fetch-mpv.sh
ohpm install --all
hvigorw --mode module -p product=default -p module=entry@default assembleHap --no-daemon
```

`fetch-mpv.sh` 从固定的 YourPipe 版本获取 libmpv 并校验 SHA-256。构建产物是 `entry/build/default/outputs/default/entry-default-unsigned.hap`。真机安装前，在 DevEco Studio 中配置自己的调试签名。

在 macOS 上可用 `swift tools/render-icon.swift AppScope/resources/base/media/tudoupi_icon.png` 重新生成启动图标。

## 许可证与鸣谢

土豆皮源代码采用 [GNU GPL v3.0](LICENSE)，基于 [Qtube](https://github.com/llnode/Qtube) 的开源代码修改和功能添加形成，部分功能性代码参考了 [YourPipe](https://github.com/Ember5843/YourPipe) 的实现。播放器依赖和图标的来源见 [第三方声明](THIRD_PARTY_NOTICES.md)。土豆皮是独立项目。YouTube 及 YouTube Premium 的商标归各自权利人所有。
