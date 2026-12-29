<h1 align="center">
  <img src="macos/Runner/Assets.xcassets/TinglanIcon.appiconset/app_icon_128.png" width="48" align="absmiddle" alt="听澜的浪花音符图标">
  听澜 · Tinglan
</h1>

<p align="center">
  <strong>开源的跨平台音乐播放器，离线听本地歌曲，直连你的 NAS。</strong><br>
  An open-source player for local and self-hosted music · <a href="README.en.md">English guide</a>
</p>

<p align="center">
  <strong><a href="#下载与安装">下载 v0.2.0</a></strong> ·
  <a href="#开始听歌">快速上手</a> ·
  <a href="docs/guide.md">手册</a> ·
  <a href="#参与贡献">贡献</a> ·
  <a href="https://github.com/foqianyilishazi/tinglan/issues">反馈</a>
</p>

![听澜桌面端的 Navidrome 曲库与手机端的深色播放页](docs/preview/overview.webp)

<p align="center">
  <a href="docs/preview/desktop.webp">桌面曲库</a> ·
  <a href="docs/preview/services.webp">音乐来源</a> ·
  <a href="docs/preview/search.webp">搜索</a> ·
  <a href="docs/preview/player.webp">播放页</a><br>
  <sub>听澜界面预览，曲目和播放状态为示例数据。</sub>
</p>

## 开始听歌

**无需注册听澜账号，也不用额外部署服务器。** 第一次试用，选「本地音乐」就能开始。进入曲库后，可在「我的 → 语言」切换简体中文、繁体中文、英语或日语。

- **手机或电脑里的歌**：选「本地音乐 → 导入本地音乐」，多选 MP3、FLAC、M4A 等文件，点一首就能听。听澜保存一份副本，断网也能播放，移除副本不会删除原文件。
- **NAS 或音乐服务器**：选 Navidrome、Subsonic、Jellyfin、Emby、Plex 或群晖 Audio Station，填好 HTTPS 地址和登录信息，点「连接」。也可以用 [WebDAV](docs/guide.md#服务说明) 浏览音乐目录、打开 M3U / M3U8 歌单。
- **自备 Meting 接口**：填入[兼容接口](docs/gateway.md)的地址和所需凭据，一次搜索网易云、QQ 音乐、汽水音乐和酷狗音乐。每首歌都会标明来源。听澜不提供在线曲库，播放与下载取决于服务和授权。

在「我的 → 切换音乐服务」随时换来源。下次启动默认回到上次的服务，不会自动播放。[连接示例](docs/guide.md#选择音乐来源)

## 试试这几种听法

- **找出曲库里没听过的歌。** 在「搜索」页新建一张[规则歌单](docs/guide.md#规则歌单和备份)，填入喜欢的歌手名，选「未播放」。每次打开，歌单都会根据本机的播放记录重新筛选。
- **一次查本机和服务器。** [同步曲库索引](docs/guide.md#同步曲库索引)后，按歌名、歌手或专辑就能同时查到本机和当前账号的歌曲。同步只保存曲目信息，出门前记得另外缓存想离线听的歌。
- **想起哪首，就插播哪首。** 在队列里搜索，选「移到下一首」，不用打断正在播放的歌。重开应用后，点「继续播放」接着听上次的队列和进度。
- **跟着歌词听，听完就睡。** 导入带时间标记的 LRC，点一句就跳到那一段。睡前把[睡眠定时](docs/guide.md#队列睡眠与续播)设成「播完当前歌曲」，即使开着单曲循环也会停。

## 下载与安装

[GitHub 发布页 · v0.2.0](https://github.com/foqianyilishazi/tinglan/releases/tag/v0.2.0) · [更新内容与安装指南](docs/release-0.2.0.md) · [SHA-256 校验文件](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/SHA256SUMS)

| 选择平台下载 | 安装前请注意 |
| --- | --- |
| [Windows x64 · EXE](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/Tinglan-0.2.0.11-windows-x64-setup.exe) | 安装程序未签名，需 Microsoft Visual C++ x64 运行库。 |
| [Ubuntu 24.04 amd64 · DEB](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/Tinglan-0.2.0%2B11-amd64.deb) | 用 `apt` 安装，其他发行版尚未验证。 |
| [macOS 12+ · ZIP](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/OpenM-0.2.0-macos-universal-local-adhoc.zip) | Apple Silicon 和 Intel 通用包。仅本地临时签名，未公证。 |
| [Android ARM64 · APK](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/OpenM-0.2.0-android-arm64-unsigned.apk) | **未签名，不能直接安装**，需自行签名。 |
| [iOS arm64 · IPA](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/OpenM-0.2.0-ios-arm64-unsigned.ipa) | **未签名，不能直接安装**，需自行配置权限、描述文件和签名。 |

升级前请先[保护曲库](docs/release-0.2.0.md#升级前保护曲库)。已有导出功能的版本，可用「我的 → 备份与恢复 → 导出备份」将文件保存到应用外。**Android v0.1.7 调试版没有导出入口，请保留原应用，不要卸载或清除数据。**

## 从源码运行

听澜的工程名是 `OpenM`。准备好 Flutter 3.38.5（含 Dart 3.10.4）、Rust stable 和[目标平台工具链](docs/guide.md#平台构建)。以 macOS 为例：

```sh
git clone https://github.com/foqianyilishazi/tinglan.git
cd tinglan
flutter pub get
flutter devices
flutter run -d macos
```

其他平台把 `macos` 换成 `flutter devices` 列出的设备 ID。首次构建会自动调用 Cargo 编译 Rust 核心。运行后选「本地音乐」即可体验，无需配置在线服务。

[构建说明](docs/guide.md#从源码运行) · [运行测试](docs/guide.md#验证) · [设计与实现](DESIGN.md) · [产品范围](PRODUCT.md)

## 参与贡献

- **分享使用体验**：哪种设备、音乐服务或音频格式没能顺利播放？先看看[常见问题](SUPPORT.md)，再到 [GitHub Issues](https://github.com/foqianyilishazi/tinglan/issues) 留下版本、复现步骤和预期结果。请遮住私人地址、账号和令牌。
- **完善文档和翻译**：如果某一步让你卡住了，欢迎把走通的步骤补进[使用手册](docs/guide.md)，或帮忙改进[界面翻译](lib/core/l10n.dart)。
- **提交代码**：从一个小改动开始，附上验证步骤，修复问题时尽量补一条回归测试。涉及新服务或较大的交互调整，建议先开 Issue 讨论，再提交 Pull Request。

[MIT 许可证](LICENSE) · Copyright (c) 2026 foqianyilishazi。分发时请保留版权和许可声明，第三方依赖遵循各自的许可证。
