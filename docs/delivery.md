# 听澜 · OpenM 0.1.2+3 本机交付记录

2026-12-18 · 调试构建 · 应用 ID：`app.openm.openm`

## 四阶段进度 · 第一批

| 阶段 | 0.1.2 已接入 | 还需验证或继续开发 |
| --- | --- | --- |
| 1 · 连续播放 | 点歌跨页接播、队列编辑、提前解析、网络重试、离线重复项与随机次序续播 | 真机锁屏、长时间弱网与系统中断 |
| 2 · 音乐库 | 同类多个服务器、可选记住登录、本机专辑/艺术家/最近播放 | 系统凭据真机读写、远端收藏及歌单写入、更多筛选 |
| 3 · 播放体验 | 封面取色、源文件信息、睡眠定时、队列定位和拖动 | 桌面独立迷你窗、歌词体验和更多来源的音质信息 |
| 4 · 分发 | 三端调试构建、macOS DMG、归档及校验脚本 | 正式签名与公证、TestFlight、Android 发布版、Windows/Linux 整包、更新与备份 |

本轮手机渲染预览（模拟数据）：[播放页](tinglan-playing.png) · [队列](tinglan-queue.png) · [睡眠定时](tinglan-sleep.png)。下文保留的早期截图用于说明既有流程，具体按钮以当前客户端为准。

## 安装与校验

本次交付目录为项目根目录下的 `build/deliverables/`。该目录不进入 Git，运行 `flutter clean` 前先将需要保留的文件拷出。重新构建后的文件应重新计算校验值。

| 文件 | 适用设备 | 使用方式 |
| --- | --- | --- |
| `OpenM-0.1.2-android-arm64-debug.apk` | Android 7.0+，ARM64 | 直接在手机上打开 APK 安装，或在已授权的开发设备上用下方命令安装。 |
| `OpenM-0.1.2-macos-arm64-debug.dmg` | macOS 12+，Apple Silicon | 打开后将「听澜」拖入「应用程序」。与 ZIP 是同一个本机调试版，非公证发行版。 |
| `OpenM-0.1.2-macos-arm64-debug.zip` | macOS 12+，Apple Silicon | 解压得到 `听澜.app`。本机 ad hoc 签名，未做 Developer ID 签名或公证；其他 Mac 若拒绝打开，可从源码构建。 |
| `OpenM-0.1.2-ios-arm64-unsigned-debug.zip` | iOS 15+，ARM64 真机 | 内含未签名的 `Runner.app`，不是可安装的 IPA 或模拟器包。请用 Xcode 打开 `ios/Runner.xcworkspace`，选择自己的签名团队、有效的 Bundle ID 和真机后运行。 |
| `OpenM-0.1.2-ios-simulator-arm64-debug.zip` | Apple Silicon Mac 上的 iOS 模拟器 | 解压到单独目录，将其中的 `Runner.app` 拖入已启动的 iOS 模拟器。不能安装在真机上。 |

**Mac 升级**：用 ⌘Q 完全退出旧版，再通过 DMG 或 ZIP 安装 0.1.2，打开带有[蓝底音符图标](tinglan-macos-icon.png)的 `听澜.app`。两版沿用同一个应用标识，保留原曲库和歌单。如曾固定旧版，移除旧 Dock 快捷方式，再把新应用拖到 Dock。无需清除系统缓存或删除应用数据。

在项目根目录执行，五项都应显示 `OK`：

```sh
shasum -a 256 -c build/deliverables/SHA256SUMS
```

如仅拷出了交付目录，进入该目录执行 `sed 's|  build/deliverables/|  |' SHA256SUMS | shasum -a 256 -c -`。安装 Android 调试包：

```sh
adb install -r build/deliverables/OpenM-0.1.2-android-arm64-debug.apk
```

升级要求设备上的旧包与当前包签名一致。如果提示签名冲突，不要直接卸载，卸载会清除应用私有曲库、缓存和歌单。正式发布前需要单独配置发布签名，不能使用调试密钥。

## 重建调试包

在 Apple Silicon Mac 准备好 [Flutter、Rust 目标和平台依赖](../README.md#平台构建)，先运行 `flutter pub get`，再在项目根目录运行 `bash tool/build-client.sh`。默认从 `lib/main.dart` 构建通用客户端。在本机可用环境变量 `OPENM_DEFAULT_METING_URL` 指定不含凭据的 HTTPS 地址，不要把个人地址写入脚本。

只复核并重打现有调试产物可运行 `bash tool/package-client.sh`。脚本从 pubspec 获取版本，依次验证包版本、架构、签名状态和原生库符号，创建并校验 DMG，最终刷新 SHA-256 清单。Android SDK 默认取 `ANDROID_HOME`、`ANDROID_SDK_ROOT` 或 `~/Library/Android/sdk`，Build Tools 默认 36.0.0，可用 `ANDROID_BUILD_TOOLS` 指定版本。中间文件与旧清单保留在 `build/package.*/`，不纳入 Git。

## 客户端入口

安装后冷启动先显示[漂流开场](tinglan-drift.mp4)，轻触可跳过。随后显示「选择音乐来源」，不会自动访问上次的服务器。保留 Meting、Subsonic、Navidrome 和本地音乐，支持 **Jellyfin、Emby、Audio Station、Plex、WebDAV** 五个客户端直连入口。无需部署 OpenM 服务。选择对应服务，填写最终 HTTPS 地址和访问凭据，点「测试连接 → 进入」，或直接点「连接」。详见[各服务填写说明](../README.md#选择音乐来源)。

Meting 保留原有的 Bearer Token 直连方式，不生成 OpenMusic 签名。用户已确认调整后台校验设置后连接成功；本轮未更改服务器设置。本次本机构建预填用户提供的 Meting 地址，默认酷狗音乐，未内置凭据。请勿将个人配置版当作通用版分发。

## 听澜界面与曲库更新

- 三端应用显示名和图标、服务选择、连接表单、曲库与播放器已更新。原应用标识和数据库沿用 OpenM。[迷你播放器](navidrome-mini.png) · [浅色播放页](navidrome-playing.png) · [深色播放页](navidrome-night.png)。
- Jellyfin、Emby、Audio Station 和 Plex 也可直接打开「全部音乐」「播放列表」，按账号权限读取已有歌单；群晖需提供 Playlist 接口。WebDAV 在所选目录中打开 UTF-8 M3U/M3U8，按相对路径播放，不跟随外链。
- 五个入口均有模拟协议及 Widget 交互验证，覆盖选择、登录、歌单、播放队列与切换。下列 Navidrome 实例验证来自此前版本，不代表已连接其他真实服务器。

## Navidrome / Subsonic 曲库更新

原先「首页」只请求随机歌曲，「音乐库」仅显示本机内容。现在可以直接在[首页](navidrome-home.png)打开[全部音乐](navidrome-songs.png)和[播放列表](navidrome-lists.png)。服务端歌单按当前账号权限读取，点开[歌单详情](navidrome-detail.png)可按原顺序播放，不会修改远端数据。上述预览为示例数据的 Flutter 渲染。本地歌单和下载仍在「音乐库 → 本机」。

- **真实协议验证**：在回环地址临时运行 Navidrome 0.65.0，用临时 CA 的 HTTPS 入口和独立测试账号，OpenM 客户端读取 106 首自生成 WAV（100 + 6，106 个不同 ID）、随机推荐、关键词搜索和已创建的歌单。歌单内容为 A → B → A，顺序与重复项均吻合。经取流接口下载 16,044 字节 WAV 后切回本机，可从缓存解析和读取。未访问用户服务器，不代表真机解码或音响输出已验证。
- **自动化覆盖**：包含 201 首跨页去重、1,024 首歌单、保留重复项及下标、权限失败和空歌单区分、刷新重试、加载中取消和切换服务。320×568 双倍字号已回归。

## 客户端验收

- **底栏播放模式**：[桌面](mode-desktop.png) · [手机](navidrome-mini.png)。点歌名右边的图标切换顺序、列表循环、单曲循环、随机。覆盖与完整播放页双向同步、320×568 双倍字号、系统媒体状态、离线模式恢复及随机跨轮回退。
- **自然切歌**：Mac 原生播放器播放三段临时静音 WAV，修复前第二首加载即报错，修复后三首按序就绪并在末曲停止。另用本机回环 HTTP 分段取流测试四种播放模式，均通过。只验证实际解码、状态切换和请求，未测扬声器音质或用户服务器的在线链接。
- **应用图标**：macOS 改用 `TinglanIcon` 资源和 `听澜.app` 名称。检查解压后系统返回的文件图标，并用隔离副本启动验证运行中图标，均为蓝底音符。Android 已检查 APK 内自适应、主题和通知资源；Windows 已替换 ICO，Linux 已绑定已有品牌资产，未构建这两个桌面端的整包。
- **连接表单**：八个在线服务共用分组表单，检查空白、已填、焦点、长地址换行和小屏键盘状态。Flutter 渲染示例：[Meting 桌面](connection-meting.png) · [320×568 小屏](connection-small.png)。
- **歌单排序**：[歌单入口](navidrome-detail.png) · [桌面侧栏](playlist-sort-desktop.png) · [手机菜单](playlist-sort-phone.png)（模拟数据）。覆盖九种排序、还原、本机重开记忆、远端刷新、重复歌曲高亮和按新顺序播放。若入单时间不完整，显示原序或倒序提示，不将入库时间当作入单时间。

- **漂流开场**：从 Flutter 组件逐帧渲染[动画](tinglan-drift.mp4)、[浅色画面](tinglan-launch.png)和[深色画面](tinglan-launch-night.png)。已覆盖轻触跳过、初始化延迟与失败、减少动态效果、选服[列表视图](tinglan-list.png)与尺寸切换。未进行物理设备启动耗时测量。

- **首屏**：[桌面布局预览](openm-services-desktop.png)由 Flutter Widget 渲染（1024×664），不是系统截屏。[iPhone SE 第三代首屏](openm-services-iphone.png)为 iOS 18.6 模拟器安装听澜版后的冷启动截图，另有[深色模式](openm-iphone-se-dark.png)。两种尺寸下，八个在线入口和本地音乐均可见。
- **交互**：320×568、2 倍字号下检查五种新增服务的表单；验证 WebDAV 子目录、播放本目录、返回上级和切换服务，以及 Plex 试连、推荐、搜索和播放地址解析。测试覆盖原有的 Meting 鉴权提示和 Navidrome 登录。
- **网络与凭据**：五种新增服务均用模拟协议响应验证。额外使用本机 Caddy、临时 CA 和模拟 WebDAV 目录，实际经 HTTPS 验证带凭据的 PROPFIND、WAV 分段读取、下载及切换到本地模式后的离线读取。取消 DSM 发现请求后不会继续发送账号与 OTP；切换服务时，迟到的 WebDAV 下载不会被登记或留下临时文件。尚未使用真实账号验证设备播放。
- **自动化**：Flutter 225 项（含 4 项可选本机 HTTPS 测试）、Rust 5 项通过。Dart 格式、Flutter 静态分析、Rust fmt 和 Clippy 通过。
- **构建**：五个文件的完整性和 SHA-256 通过；Android 调试签名 v2、ZIP 16 KB 对齐通过；macOS 与 iOS 模拟器解压后签名深检通过。两份 iOS 包中主程序、调试动态库与各 framework 的目标平台已逐一核对，真机包未签名。

## 真机验收清单

1. 先断网，选「本地音乐」，导入两首歌曲，从歌单播放，拖到中段后暂停。退出并重启，确认仍先选服务且不自动播放，再选「本地音乐」点「继续播放」核对位置、顺序和循环模式。
2. 从同一列表连续播放至少三首，先验证自然切歌和最后一首停止，再用底栏同一按钮逐个切换列表循环、单曲循环和随机播放。锁屏检查耳机切歌、拔出暂停、来电中断和手动暂停后不自动恢复。观察长时间播放的耗电和内存。
3. 在 Meting 选择音源并测试连接，验证拒绝访问时停在表单、授权成功后可搜索和播放。用同一账号对照 Navidrome 网页版：打开「全部音乐」，在底部加载下一页或点「播放全部」取完其余页；打开「播放列表」对照已有歌单的曲目、顺序和数量，刷新后确认服务器更改可见。确认随机推荐、搜索和播放正常。
4. 在 Jellyfin / Emby 验证登录、搜索、封面和直接播放。用启用 OTP 的 DSM 账号连接 Audio Station，确认能读取音乐库。用有音乐库访问权的 X-Plex-Token 连接 Plex，确认能搜索歌名并拖动进度。
5. 选择 WebDAV 音乐目录，验证中文文件夹和含空格的文件名、M3U8 相对路径与重复歌曲、同名封面与 LRC、播放本目录、返回上级和下载。检查账号无权限或服务器要求重定向时的提示。
6. 切换服务，确认播放已停止、可重新选服务；默认只预填上次地址。主动选择「记住登录」后，从「已存服务器」打开并检查回填，修改地址应清除登录信息。确认忘记后不再列出该档案。下载完成后断网重启，选「本地音乐」检查已缓存曲目、歌词和歌单；删除缓存后歌词和歌单应保留。
7. 打开含重复曲目的 Navidrome 播放列表，点歌后切换「按添加时间倒序」，确认播放不中断、当前队列不变。点「播放全部」核对新队列，再选「原始顺序」与服务器对照。若菜单提示缺少添加时间，倒序应与服务器返回顺序相反。
8. 从「全部音乐」第一页最后一首开始播放，不点「加载更多」。验证进入下一页、拖动队列不打断当前歌曲、随机模式的「下一首播放」生效；请求中拔耳机应保持暂停。
9. 在单曲循环下选择「播完当前歌曲」，核对结束时暂停、队列保留。打开本机专辑和艺术家详情，清空最近播放后不要删除本机文件或续播记录。

以上设备实测、真实上游联调、iOS 签名和正式发行尚未完成。Windows 和 Linux 仅完成 x64 Rust 类型检查，没有交付整包。
