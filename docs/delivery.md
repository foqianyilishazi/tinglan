# 听澜 · OpenM 交付记录

## 0.2.0+11 · GitHub Release

[五端下载与 SHA256SUMS](https://github.com/foqianyilishazi/tinglan/releases/tag/v0.2.0) · [发布说明与安装指南](release-0.2.0.md)

GitHub 渠道提供 Android ARM64 无签名 APK、iOS 真机无签名 IPA、macOS 通用 ad hoc ZIP、Windows x64 未签名 EXE 和 Ubuntu 24.04 amd64 DEB。移动端须自行签名，macOS 未公证。Windows 与 Ubuntu 由 `desktop.yml` 构建。本次不提供迁移调试包、商店包或正式证书签名的附件。

## 内部候选包与证书签名流程（非 GitHub 附件）

以下命令从项目根目录执行，不会发布 Release。八件套检查及 `--release` 需要额外的签名材料，不能用于验收上述无签名移动包。

- Android：`java tool/AndroidSigning.java aab tinglan-release.p12` 使用已有密钥打商店包，换成 `apk` 打直装包。核对独立保存的正式指纹，密码只在本机弹窗输入。`bash tool/verify-android-bundle.sh 文件.aab` 使用 JDK 17+、AGP 8.11.1 的 Gradle 缓存检查 protobuf 清单、ARM64 库及逐项 JAR 签名；与 APK 共用 `OPENM_ANDROID_CERT_SHA256`。
- iOS：先运行 `bash tool/package-ios-release.sh preflight`，检查本机工具和发行身份。存在多个团队时，通过本机环境变量 `OPENM_IOS_TEAM_ID` 指定团队；不要将团队配置写入仓库。预检不代表描述文件有效。
  - 开发者确认主应用 `com.fengshang.openm` 与小组件 `com.fengshang.openm.ListeningWidget` 已注册，主应用已开启 Apple 授予的 CarPlay Audio App（CarPlay framework）能力。同团队、用途匹配的有效证书可复用，但两个目标仍各需匹配的描述文件。新应用不能覆盖旧 ID 的安装，也不会自动迁移曲库和登录信息；迁移前保留旧应用和原始音频。
  - 仅 Runner 声明车载权限。IPA 校验要求主应用的最终签名和内嵌描述文件均含布尔值为 `true` 的 `com.apple.developer.carplay-audio`，小组件两处均不得含此项。另核对后台音频、`PhoneSceneDelegate` / `CarPlaySceneDelegate` 双场景及未自动装载 Main storyboard。
  - `bash tool/package-ios-release.sh rehearse /路径/Tinglan.xcarchive` 校验归档的应用 ID、版本和团队，临时导出并验签，完成后删除临时 IPA。不启用描述文件更新。
  - 仅获准让 Xcode 联网更新描述文件时运行 `bash tool/package-ios-release.sh build`。从源码归档，固定本地导出，不自动改构建号、不上传。版本目录或候选根目录已有同名 IPA 时停止。独立验包使用 `bash tool/verify-ios-release.sh 文件.ipa`；设置上述团队变量可额外核对预期团队。
- macOS：在具有 `aarch64-apple-darwin` 和 `x86_64-apple-darwin` 的 Rust 工具链环境执行 `bash tool/build-macos-universal.sh`，再执行 `bash tool/package-macos-release.sh local universal`。每个 Mach-O 都要有两种架构，Rust 两个导出也要逐架构通过。`bash tool/package-macos-release.sh preflight` 仅检查工具、Developer ID 身份和公证档案名，不联网验证凭据。正式配置见下文；仅获准提交时才用 `notarize universal`。
  - 本地 ad hoc 签名没有团队 ID，不启用 Hardened Runtime，否则系统可能在启动时拒绝加载内嵌框架。正式包仍须启用 Hardened Runtime，所有架构及框架须使用同一 Developer ID 团队。
  - 静态验签不能代替启动测试。分别解压并验签两个 ZIP，在图形会话中退出听澜后执行 `swift tool/smoke-macos.swift /解压目录/听澜.app`。测试使用当前用户的正常应用容器，检查启动完成及可见窗口，再请求该实例正常退出。通用包在 Apple Silicon 上正常启动不代表 Intel 实机通过。
- 打包脚本输出到 `build/candidates/`。将核验过的候选文件按原名放入版本子目录，不覆盖旧包；从该目录对下面八份文件生成 `SHA256SUMS`（文件名不带目录）。保留独立可信的校验记录，不能靠重算清单消除不匹配。
- 在 macOS 安装 Xcode、Android SDK Build Tools 36、Python 3、支持 zstd 的 tar 和已认证的 `gh`。从可信记录设置 `OPENM_ANDROID_CERT_SHA256`，保留 `build/deliverables/` 中原始 v0.1.7 调试 APK，然后执行：

```sh
python3 tool/verify-candidates.py 50998287285 6b02769a2836710062f5a7633c7efac592fdd4a9
```

校验范围：迁移 APK、正式 APK/AAB、发行 IPA、ARM64 和通用 ad hoc ZIP、Windows EXE、Ubuntu DEB。脚本读取 GitHub 运行记录，检查两端四阶段日志和归档摘要，可加 `--cache 目录` 复用按 artifact ID 命名的 ZIP。归档或日志过期时需重新构建并更新运行号及可信提交，不能跳过校验。当前候选包分批构建，不能替代最终同一提交的发行验收。

### Windows 安装包签名

仅在可信 Windows 签名机上使用 PowerShell 7 和 Windows SDK 的 `signtool.exe`。把通过上述 CI 归档校验的原始安装包放在 `build/candidates/<版本>/`。签名证书须位于 `CurrentUser\My`，有可用私钥及受信任的代码签名证书链。通过独立可信记录设置 `OPENM_WINDOWS_CERT_SHA256`（证书 DER 的 SHA-256，64 位十六进制，不带冒号）。不要向仓库或 CI 提交证书、私钥或口令。

```powershell
.\tool\package-windows-release.ps1 -Mode preflight
# $ciHash 为已核验的原始 EXE 摘要，不是 Actions ZIP 摘要；$tsa 为获准的 HTTPS 时间戳地址。
.\tool\package-windows-release.ps1 -Mode sign -ExpectedSha256 $ciHash -TimestampUrl $tsa
# $signedHash 为上一步成功输出并独立保存的签后 EXE 摘要。
.\tool\package-windows-release.ps1 -Mode verify -ExpectedSha256 $signedHash
```

只有 `sign` 调用签名和 RFC 3161 时间戳服务。SignTool 的 `/sha1` 仅用于选择证书，文件摘要和时间戳均为 SHA-256。通过系统信任、签名证书和时间戳检查后，输出到版本目录的 `signed/`，不覆盖原件。签名范围仅为安装程序，不代表内部 EXE、DLL 或卸载程序已独立签名。桌面 CI 不使用私钥，仅测试未签名包被拒绝。

### 五端正式文件检查（不会发布）

1. 从干净的 `main` 同一提交构建全部候选包，记录提交和构建来源。保留原八份文件与清单，将 Windows 签后 EXE 和已装订公证票据的 `OpenM-<版本>-macos-universal-notarized.zip` 单独放入版本目录的 `signed/`。
2. 在 Mac 上设置可信的 `OPENM_ANDROID_CERT_SHA256`、`OPENM_IOS_TEAM_ID`、`OPENM_MAC_CERT_SHA1`。从 Windows 验签记录通过独立可信渠道传入 `OPENM_WINDOWS_VERIFIED_SHA256`，不能直接取待验文件的哈希。Mac 仅比对该摘要及签名前后安装内容，不能替代 Windows Authenticode 验签。
3. 执行 `python3 tool/verify-candidates.py <桌面运行号> <本地HEAD完整提交> --release`。检查桌面运行提交、原始候选包、签后 Windows 内容、Mac 双架构签名身份、装订与 Gatekeeper。通过后列出六份发行文件摘要，不含迁移包和本地签名 ZIP。工具无法仅凭二进制证明移动端和 Mac 的源码提交，仍须人工核对构建记录和真机验收。当前历史候选集不符合这一要求。

## 历史记录：0.1.7+8 本机调试包

2026-12-18 · 调试构建 · 应用 ID：`app.openm.openm`

## 六阶段进度 · 现代播放器

| 阶段 | 0.1.7 已接入 | 还需验证或继续开发 |
| --- | --- | --- |
| 1 · 连续播放 | 点歌跨页接播、队列编辑、提前解析、网络重试、在线及离线重复项与随机次序续播 | 真机锁屏、长时间弱网与系统中断 |
| 2 · 音乐库 | 多服务档案、上次服务恢复、可选记住登录、本机专辑/艺术家、按账号最近播放、搜索历史和歌单内筛选；Navidrome 与 Subsonic 收藏、歌单写入、目录详情和可选曲库索引 | 系统凭据真机读写、不同服务器版本兼容性、大曲库性能 |
| 3 · 播放体验 | 随心听、桌面音量及快捷键、宽屏侧栏与可拖进度、封面缓存与取色、源文件信息、睡眠定时、队列定位和拖动、沉浸歌词与应用内悬浮播放器 | 系统级独立迷你窗和更多来源的音质信息 |
| 4 · 分发 | 三端调试构建、macOS DMG、归档及校验脚本、本地备份与手动更新检查 | 正式签名与公证、TestFlight、Android 发布版、Windows/Linux 整包、真机迁移 |

### 0.1.8+9 本地候选包（未发布）

- iOS：此前以旧主应用 ID `app.openm.openm` 导出过含 ListeningWidget 的 App Store Connect 分发签名 IPA，未上传，不可直接侧载。新 ID 需重新归档、导出并执行 `bash tool/verify-ios-release.sh <ipa>` 检查签名、描述文件、团队一致性、应用标识、版本、调试权限与 Rust 框架。旧包不作为新 ID 的验签依据。
- Android：ARM64 迁移调试包已核对应用 ID、签名证书与 v0.1.7 发布附件一致，构建号由 8 增至 9。它不是正式签名包，未做真机覆盖安装验证。
- macOS ARM64：`local-adhoc` ZIP 仅用于本地测试，已复验归档签名完整性，未经 Developer ID 签名和公证，不作为正式安装包。
- Windows x64 已在临时构建机安装并检查窗口响应；Ubuntu 24.04 amd64 已解包并在虚拟显示器下启动 12 秒。两者还需真实播放及升级验收。仅手动触发 GitHub Actions 的 `Desktop candidates`，不会发布 Release 或上传移动端包。

### 调试版换签前的迁移

1. 已发布的 v0.1.7 没有导出入口。先核对旧包签名，用**相同签名和应用 ID** 的含备份功能的过渡版升级；若做不到，保留原安装和原始音频，不要先卸载。正式交付前递增版本和构建号，不替换旧标签。
2. 暂停导入，确认有足够空间容纳临时文件和导出文件。设置 → 备份与恢复 → 导出备份，将 `.tinglan` 保存到应用目录之外。文件未加密，清单上限 32 MiB，音频流式写入；SHA-256 只检查损坏，不证明来源。
3. 从 0.1.9+10 起，选择「校验与恢复」并选回导出的文件，先只读校验清单和每首音频。若提示有歌曲未包含，请重新导出，暂勿卸载。校验兼容 0.1.8 的 TL01 文件，不比较收藏、歌单或偏好的最新变化。再在另一空白安装核对预览并点「确认恢复」，重启后核对本地音频、收藏、歌单顺序、本地歌词、播放记录和偏好并抽样播放。未验证前不要删除原安装。已有本地歌曲或歌单会拒绝恢复；对应偏好会被替换。
   从 0.2.0+11 内部候选构建起，如果恢复意外中断且重启后本地曲库仍为空，可重新选择原备份校验并恢复。已移入的同名普通音频文件只有长度、SHA-256 与备份一致才会复用，不覆盖内容冲突的文件，不复用符号链接。若重启后歌曲和歌单已经出现，先核对内容，不要清空曲库。
4. 不含在线条目、下载缓存、封面、队列、服务连接和登录凭据。切换正式包后重新登录、重新下载。设置 → 检查更新仅访问 GitHub Latest，按稳定版三段数字比较，提供官方发布页链接，不自动安装。

### 桌面候选安装包（需原生构建验收）

- Ubuntu 24.04 amd64：准备 Flutter Linux、Rust、libmpv-dev、dpkg 后执行 `bash tool/package-linux.sh`。生成 deb 并检查控制信息和文件清单。
- Windows x64：准备 Flutter Windows、MSVC、Rust MSVC、Inno Setup 6.3+，先 `flutter build windows --release`，再 `ISCC.exe tool\tinglan.iss`。目标机需有 VC++ x64 运行库。
- 产物在 `build/installers/`。从 `main` 手动运行 `gh workflow run desktop.yml --ref main`，在 GitHub 托管的临时机器上重建 0.1.8+9，安装、启动、写入测试曲库，再覆盖升级至当前版本并启动、卸载。检查新二进制、旧库重新打开、SQLite 完整性、WAV 文件、收藏、歌单和语言设置。仅上传当前安装包，不上传测试数据。测试直接写入临时库，不代替真实导入、播放、签名及用户环境验收。
- 曲库基线：`flutter test --no-pub --dart-define=OPENM_LARGE_LIBRARY=true --dart-define=OPENM_LIBRARY_100K=true test/large_library_test.dart -r expanded`。两个开关分别启用一万首和十万首，可单独使用。测试在临时目录生成 SQLite 记录和空文件，分别计时打开曲库、读取完整歌单，再逐首核对顺序。计时不含生成和清理数据，不测真实音频解码、界面流畅度、续航或持续播放。

新版 Flutter 渲染预览（模拟数据）：[桌面续播](tinglan-resume.png) · [手机续播](tinglan-resume-phone.png) · [桌面播放页](tinglan-player-desktop.png) · [手机播放页](tinglan-player-phone.png) · [桌面播放栏](mode-desktop.png) · [深色手机](navidrome-mini.png) · [Meting](tinglan-search.png) · [本地导入](tinglan-empty.png)。

其他功能：[服务器歌单](navidrome-playlists.png) · [专辑详情](navidrome-album.png) · [沉浸歌词](tinglan-lyrics.png) · [悬浮播放器](tinglan-floating.png)。下文保留的早期截图用于说明既有流程，具体按钮以当前客户端为准。

## 安装与校验

本次交付目录为项目根目录下的 `build/deliverables/`。该目录不进入 Git，运行 `flutter clean` 前先将需要保留的文件拷出。重新构建后的文件应重新计算校验值。

| 文件 | 适用设备 | 使用方式 |
| --- | --- | --- |
| `OpenM-0.1.7-android-arm64-debug.apk` | Android 7.0+，ARM64 | 直接在手机上打开 APK 安装，或在已授权的开发设备上用下方命令安装。 |
| `OpenM-0.1.7-macos-arm64-debug.dmg` | macOS 12+，Apple Silicon | 打开后将「听澜」拖入「应用程序」。与 ZIP 是同一个本机调试版，非公证发行版。 |
| `OpenM-0.1.7-macos-arm64-debug.zip` | macOS 12+，Apple Silicon | 解压得到 `听澜.app`。本机调试签名，未做 Developer ID 签名或公证；其他 Mac 若拒绝打开，可从源码构建。 |
| `OpenM-0.1.7-ios-arm64-unsigned-debug.zip` | iOS ARM64 真机 | 内含未签名的 `Runner.app`，不是可安装的 IPA。请用 Xcode 打开 `ios/Runner.xcworkspace`，选择自己的签名团队、有效的 Bundle ID 和真机后运行。 |
| `OpenM-0.1.7-ios-simulator-arm64-debug.zip` | Apple Silicon Mac 上的 iOS 模拟器 | 解压到单独目录，将其中的 `Runner.app` 拖入已启动的 iOS 模拟器。不能安装在真机上。 |

**Mac 升级**：用 ⌘Q 完全退出旧版，再通过 DMG 或 ZIP 安装 0.1.7，打开带有[蓝底音符图标](tinglan-macos-icon.png)的 `听澜.app`。两版沿用同一个应用标识，保留原曲库和歌单。无需清除系统缓存或删除应用数据。

在项目根目录执行，五项都应显示 `OK`：

```sh
shasum -a 256 -c build/deliverables/SHA256SUMS
```

如仅拷出了交付目录，进入该目录执行 `sed 's|  build/deliverables/|  |' SHA256SUMS | shasum -a 256 -c -`。安装 Android 调试包：

adb install -r build/deliverables/OpenM-0.1.7-android-arm64-debug.apk
```

升级要求设备上的旧包与当前包签名一致。如果提示签名冲突，不要直接卸载，卸载会清除应用私有曲库、缓存和歌单。正式发布前需要单独配置发布签名，不能使用调试密钥。

## Apple 芯片 Release 编译自检（不签名、不发布）

只安装了 `aarch64-apple-darwin` 的 Mac 不应直接构建通用双架构包。先更新 Release 配置，再对本次 Xcode 构建限定 ARM64，不改变项目默认架构：

```sh
flutter build ios --release --no-pub --no-codesign
flutter build macos --release --no-pub --config-only
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Release \
  -destination 'generic/platform=macOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  BUILD_DIR="$PWD/build/macos/Build/Products" -quiet build
```

这会更新 `build/ios/iphoneos/Runner.app`。重新打调试包请运行完整的 `build-client.sh`，不要直接复用 Release 输出。

## 重建调试包

在 Apple Silicon Mac 准备好 [Flutter、Rust 目标和平台依赖](../README.md#平台构建)，先运行 `flutter pub get`，再在项目根目录运行 `bash tool/build-client.sh`。默认从 `lib/main.dart` 构建通用客户端。在本机可用环境变量 `OPENM_DEFAULT_METING_URL` 指定不含凭据的 HTTPS 地址，不要把个人地址写入脚本。

只复核并重打现有调试产物可运行 `bash tool/package-client.sh`。脚本从 pubspec 获取版本，依次验证包版本、架构、签名状态和原生库符号，创建并校验 DMG，最终刷新 SHA-256 清单。Android SDK 默认取 `ANDROID_HOME`、`ANDROID_SDK_ROOT` 或 `~/Library/Android/sdk`，Build Tools 默认 36.0.0，可用 `ANDROID_BUILD_TOOLS` 指定版本。中间文件与旧清单保留在 `build/package.*/`，不纳入 Git。

## 客户端入口

安装后冷启动先显示[漂流开场](tinglan-drift.mp4)，轻触可跳过。首次显示「选择音乐来源」，后续默认打开上次成功进入的服务。从 0.1.3 或更早版本升级，在线服务需手动进入一次。保留 Meting、Subsonic、Navidrome 和本地音乐，支持 **Jellyfin、Emby、Audio Station、Plex、WebDAV** 五个客户端直连入口。无需部署 OpenM 服务。选择对应服务，填写最终 HTTPS 地址和访问凭据，点「测试连接 → 进入」，或直接点「连接」。详见[各服务填写说明](../README.md#选择音乐来源)。

当前源码（不代表已发布的 v0.1.7 附件）：Meting 直连和 OpenM JSON 均不再选择默认音源。自建服务先升级网关，再更新客户端；直连第三方服务须支持不带 `server` 的搜索。结果逐首显示来源，播放、歌词和封面仍按该来源请求。请勿将个人配置版当作通用版分发。

## 正式分发前检查（不属于上述调试包）

- 新版本须更新 `pubspec.yaml` 的版本与构建号，不覆盖已发布标签。使用干净工作区、通用配置和同一提交完成全量测试与打包。
- macOS 本机签名向导（JDK 17+）：从项目根目录执行 `java tool/AndroidSigning.java`，选择项目外已有的正式密钥库，在本机隐藏输入密码。核对证书与可信记录一致后确认；若密钥密码不同，按提示单独输入。向导只为本次打包传入下面五个变量，不写入 shell 配置，不上传 APK。不确定证书时取消。
- Android ARM64：未注入凭据时 Release 不再使用调试签名。由发布负责人在受保护的构建环境注入 `OPENM_ANDROID_STORE_FILE`（仓库外的密钥库绝对路径）、`OPENM_ANDROID_STORE_PASSWORD`、`OPENM_ANDROID_KEY_ALIAS`、`OPENM_ANDROID_KEY_PASSWORD`。不要把密钥或密码写入源码、日志或命令行。用可信记录中的正式签名证书 SHA-256（64 位十六进制，不含冒号）设置 `OPENM_ANDROID_CERT_SHA256`，不要从待验 APK 反向指定。

```sh
bash tool/package-android-release.sh
```

- 校验脚本检查应用 ID、版本、禁用调试、压缩完整性、ZIP 对齐、ARM64 核心库、签名和证书指纹。仅在通过后记录 APK 摘要。正式密钥与调试密钥不同，不能直接覆盖调试安装；先验证迁移和备份，再安排切换。
- iOS 旧 ID 的发行 IPA 已在本地签名，未上传；新 ID 尚未验签。
- macOS 按上文编译 ARM64 Release，再执行 `bash tool/package-macos-release.sh local` 做离线演练。正式分发须在 Xcode 配置 Developer ID Application，使用 `security find-identity -v -p codesigning` 核对并设置 `OPENM_MAC_CERT_SHA1`（40 位证书指纹）。执行 `xcrun notarytool store-credentials openm-notary` 交互保存凭据，设置 `OPENM_NOTARY_PROFILE=openm-notary`。仅在允许向 Apple 提交 macOS 包时运行 `bash tool/package-macos-release.sh notarize`。脚本逐层签名、公证、装订并复验归档，不上传 iOS 包。新机器安装仍需实测。
- 真实 Meting 联调仅在 macOS 手动运行。用“钥匙串访问”新建密码项目：名称 `openm-meting`，账户为受信任的完整主机名（不含协议和路径），密码为该站 Token。确保安装 `ffprobe`，将下方示例主机替换为该账户。凭据不放进环境变量、启动参数、仓库或附件。一次聚合搜索，每源首条分别探测音频片段、歌词、封面；不跟随媒体重定向，不代替真机播放验收。

```sh
flutter test --no-pub --dart-define=OPENM_METING_HOST=music.example --dart-define=OPENM_QUERY=晴天 tool/live_meting_test.dart -r expanded
```

- 真机验收：升级保留曲库与登录、四源搜索到播放及歌词封面、锁屏和来电恢复、断网后缓存续播、切换账号不串数据。记录系统版本、服务版本、构建号与复现结果。未获授权的车载功能不列入发布承诺。

## 听澜界面与曲库更新

- **0.1.7 现代播放器**：加入断点重试、错误分类、离线队列、首页续播、私人音乐库、大曲库游标搜索、批量缓存预算、服务器身份核验、双路交叉淡化、来源音质、ReplayGain、PCM16 WAV 三段均衡器、投放、Android Auto、iOS Widget 与快捷指令。上述功能已通过自动化回归；真实设备、真实外部服务器和平台授权仍按下方清单验收。
- **0.1.6 在线续播**：服务重新连接后只显示进度，不自动播放。已加载的在线队列、随机顺序、最近 50 首与每音源 12 个搜索词按账号隔离。清空最近播放不清除续播。封面磁盘缓存限制为 64 MiB、512 张。验证同名不同 ID、令牌前缀、重启、跨账号和忘记档案。
- **0.1.6 播放页**：新增桌面快捷键和应用音量，重新布局封面、进度与歌词。双倍字号下可操作播放、继续播放与历史清空。歌单支持筛选与播放结果，验证重复项排序、筛选后移除正确位置。
- **首页**：曲库服务的推荐可以先左右浏览再点播。换一批、切换标签与缩放窗口不会替换播放队列。手机保留底部导航和曲库快捷入口，桌面使用侧栏。Meting 点击建议词不自动联网搜索，本地保留手动续播。
- **回归**：Flutter 模拟桌面 1140×780、手机 390×844，分别渲染浅色与深色下的首页、播放中、Meting 和本地空库。验证 320×568 双倍字号、缩放后当前音源仍可见、推荐失败/重试/空批次、跨服务封面更新，以及桌面拖动进度、后台和队列遮挡时释放订阅。

- 三端应用显示名和图标、服务选择、连接表单、曲库与播放器已更新。原应用标识和数据库沿用 OpenM。[迷你播放器](navidrome-mini.png) · [浅色播放页](navidrome-playing.png) · [深色播放页](navidrome-night.png)。
- Jellyfin、Emby、Audio Station 和 Plex 也可直接打开「全部音乐」「播放列表」，按账号权限读取已有歌单；群晖需提供 Playlist 接口。WebDAV 在所选目录中打开 UTF-8 M3U/M3U8，按相对路径播放，不跟随外链。
- 五个入口均有模拟协议及 Widget 交互验证，覆盖选择、登录、歌单、播放队列与切换。下列 Navidrome 实例验证不代表已连接其他真实服务器。

## Navidrome / Subsonic 曲库更新

从首页或「音乐库」打开「全部音乐」「播放列表」「我的收藏」「专辑」「艺术家」。本机歌单和下载仍在「音乐库 → 本机」。浏览、排序不写回，选择「收藏到服务器」或管理服务器歌单才会修改远端数据。

- **0.1.6 本机回环复测**：在临时 Navidrome 实例读取最近添加的专辑，退出后重新登录，验证同一首重复出现的 A/B/A 队列恢复到第三项及 300 ms 进度。重新解析 HTTPS 播放地址，并下载 WAV 后验证本机解析。未连接个人服务器。
- **隔离协议验证**：本机回环运行 Navidrome 0.65.0，使用临时 CA、HTTPS 入口与独立测试账号。读取 106 首生成的 WAV 和 1 首带标签的 FLAC，共 107 个不同 ID（100 + 7）。验证随机推荐、关键词搜索、艺术家 → 专辑 → 歌曲和专辑列表；下载 16,044 字节 WAV 后切回本机，确认缓存可读取、播放地址可解析。测试结束已停止临时实例。未访问用户服务器，未验证用户设备的音频输出。
- **写入验证**：收藏、读取和取消收藏；新建空歌单、添加、改名、删除、带歌曲新建；从 A → B → A 只移除最后一个 A。自动化另覆盖排序后的重复项、取消确认、他人歌单、列表已变化、请求超时及权限变更。
- **索引验证**：打开「全部音乐 → 同步曲库」，首次写入 107 首，再次同步写入 0 首，收藏一首后更新 1 行。验证本机分页、专辑名筛选、不变时跨页接播、取消和断网保留上次结果、忘记服务清理索引。网络读取仍是全量分页，不是下载歌曲。
- **交互回归**：201 首跨页去重、1,024 首歌单、刷新、加载中取消和切换服务。覆盖 320×568 小屏索引筛选、双倍字号沉浸歌词、手动滚动后恢复、悬浮播放器拖动与停靠。

## 客户端验收

- **启动恢复**：模拟凭据库与 HTTP 服务，重开 SQLite 后连续两次恢复同一 Navidrome 地址，关闭偏好后不读凭据。另覆盖本地直达、匿名 WebDAV、同址临时账号、动态验证码、拒绝访问、超时、取消与迟到结果。验证 Meting 直连和 JSON 两种模式取消时立即关闭试搜请求。未使用个人账号。

- **底栏播放模式**：[桌面](mode-desktop.png) · [手机](navidrome-mini.png)。点模式图标切换顺序、列表循环、单曲循环、随机。覆盖与完整播放页双向同步、320×568 双倍字号、系统媒体状态、离线模式恢复及随机跨轮回退。
- **自然切歌**：Mac 原生播放器播放三段临时静音 WAV，修复前第二首加载即报错，修复后三首按序就绪并在末曲停止。另用本机回环 HTTP 分段取流测试四种播放模式，均通过。只验证实际解码、状态切换和请求，未测扬声器音质或用户服务器的在线链接。
- **应用图标**：macOS 改用 `TinglanIcon` 资源和 `听澜.app` 名称。检查解压后系统返回的文件图标，并用隔离副本启动验证运行中图标，均为蓝底音符。Android 已检查 APK 内自适应、主题和通知资源；Windows 已替换 ICO，Linux 已绑定已有品牌资产，未构建这两个桌面端的整包。
- **连接表单**：八个在线服务共用分组表单，检查空白、已填、焦点、长地址换行和小屏键盘状态。Flutter 渲染示例：[Meting 桌面](connection-meting.png) · [320×568 小屏](connection-small.png)。
- **歌单排序**：[歌单入口](navidrome-detail.png) · [桌面侧栏](playlist-sort-desktop.png) · [手机菜单](playlist-sort-phone.png)（模拟数据）。覆盖九种排序、还原、本机重开记忆、远端刷新、重复歌曲高亮和按新顺序播放。若入单时间不完整，显示原序或倒序提示，不将入库时间当作入单时间。

- **漂流开场**：从 Flutter 组件逐帧渲染[动画](tinglan-drift.mp4)、[浅色画面](tinglan-launch.png)和[深色画面](tinglan-launch-night.png)。已覆盖轻触跳过、初始化延迟与失败、减少动态效果、选服[列表视图](tinglan-list.png)与尺寸切换。未进行物理设备启动耗时测量。

- **首屏**：[桌面布局预览](openm-services-desktop.png)由 Flutter Widget 渲染（1024×664），不是系统截屏。[iPhone SE 第三代首屏](openm-services-iphone.png)为 iOS 18.6 模拟器安装听澜版后的冷启动截图，另有[深色模式](openm-iphone-se-dark.png)。两种尺寸下，八个在线入口和本地音乐均可见。
- **交互**：320×568、2 倍字号下检查五种新增服务的表单；验证 WebDAV 子目录、播放本目录、返回上级和切换服务，以及 Plex 试连、推荐、搜索和播放地址解析。测试覆盖原有的 Meting 鉴权提示和 Navidrome 登录。
- **网络与凭据**：五种新增服务均用模拟协议响应验证。额外使用本机 Caddy、临时 CA 和模拟 WebDAV 目录，实际经 HTTPS 验证带凭据的 PROPFIND、WAV 分段读取、下载及切换到本地模式后的离线读取。取消 DSM 发现请求后不会继续发送账号与 OTP；切换服务时，迟到的 WebDAV 下载不会被登记或留下临时文件。尚未使用真实账号验证设备播放。
- **自动化**：Flutter 464 项（含 4 项可选本机 HTTPS 测试）、Rust 5 项通过。137 个 Dart 文件格式与严格分析、Rust fmt 和 Clippy 通过。
- **构建**：五个文件的完整性和 SHA-256 通过；Android 调试签名 v2、ZIP 16 KB 对齐通过；macOS 与 iOS 模拟器解压后签名深检通过。两份 iOS 包中主程序、调试动态库与各 framework 的目标平台已逐一核对，真机包未签名。

## 短切歌与交叉淡化：数字回录

以下命令只生成或读取本地 WAV，不连接设备、不录音。每轮使用新目录。**获得授权后**再导入设备，低音量、同一采样时钟数字回录，只录测试信号，不录麦克风、来电或第三方内容。按文件名顺序播放一次，关闭循环、随机、睡眠、ReplayGain、均衡器和手动播放渐变，保持正常速度和固定音量。回录格式为 48 kHz、16 位 PCM WAV，单声道或立体声（只分析左声道）。

**自然切歌**：设「曲间交叉淡化」为 0 秒，顺序播放 `01.wav`、`02.wav`，完整回录一次，不超过 15 秒。

```sh
python3 -B tool/audio_probe.py generate "$HOME/tinglan-join-01"
# 完成回录后：
python3 -B tool/audio_probe.py measure "$HOME/tinglan-join-01/capture.wav"
```

净偏移为正表示增加帧，为负表示丢帧，受时钟漂移影响。两处标记之间如有至少 1 ms 的连续零样本，另报最长一段。等长静音可能净偏移为零；噪声、抖动或等长的非静音替换不一定能检出。退出码 0 仅表示测量完成，不保证无缝。

**连续交叉淡化**：Android、iOS 或 macOS 上使用下面的三段本机测试音（每段 12 秒），设「曲间交叉淡化」为 4 秒，再按 `01.wav`、`02.wav`、`03.wav` 顺序播放。使用新的回录，保留首尾少量留白，总长不超过 45 秒。

```sh
python3 -B tool/audio_probe.py generate --crossfade "$HOME/tinglan-mix-01"
# 完成回录后：
python3 -B tool/audio_probe.py measure --crossfade "$HOME/tinglan-mix-01/capture.wav"
```

有效信号预期约 28 秒，交接在第 8–12 秒和 16–20 秒。工具按 100 ms 窗口测量 400、900、1700 Hz 分量。以各窗口最强分量中的第 20 高值为参考，两个相邻分量都超过其 10% 的窗口合计应各约 3.2 秒，并非淡化只持续了 3.2 秒。硬切也可能落在同一窗口内。任一分量与线性淡化预期相差超过参考幅度的 15% 时，列出异常窗口数和首次偏离时间，退出码为 1。退出码 2 表示输入错误或信号不足。阈值仅用于筛查，不能据此判定听感、排除短于一窗的毛刺或推断真实设备表现。

**锁屏与中断另测**：用获准的本地音频，单独记录系统版本、构建号、输出路径、当时的队列位置和进度。锁屏切歌应只前进一项；耳机或蓝牙断开应保持暂停，不自动改用扬声器；来电结束仅在系统允许且播放意图未改变时继续。中断期间再按暂停、切歌或停止，旧恢复请求都不得抢播。不要将这些有意中断的场次混入连续播放回录。

离线自检：`python3 -B tool/audio_probe.py self-test`、`python3 -B tool/test_audio_probe.py`。`swift tool/audio_continuity.swift` 仅作 macOS 原生离线渲染参考，不代表应用或硬件输出。

## 八小时连续播放：采样与数字回录

工具只处理本地文件，不连接设备、不录音。需要 Python 3 和带 `silencedetect`、`astats` 的 FFmpeg。每轮使用新的私有目录，不提交回录、日志或账号信息。

```sh
python3 tool/playback_soak.py init "$HOME/tinglan-soak-01"
# 完成下面的采样和数字回录后再运行：
python3 tool/playback_soak.py analyze "$HOME/tinglan-soak-01/session.json" "$HOME/tinglan-soak-01/capture.wav"
```

1. `init` 生成 60 秒低电平 440 Hz 测试音 `loop.wav` 和 17 行采样模板。获得设备授权后再进行实测。优先使用外部数字回录，不要长时间佩戴耳机听测试音。关闭淡入淡出和睡眠定时，固定输出设备和音量，正常速度单曲循环。先短录确认信号高于检测阈值，回录和计时同步开始。只记录测试音，勿录麦克风、来电或第三方声音。
2. 单独记录设备型号、系统、构建来源、屏幕状态、输出路径与网络条件。`session.json` 中 `source` 填 `device` 或 `synthetic`，`platform` 填 `android/ios/macos/windows/linux` 之一，`memory_metric` 选 `pss`、`rss` 或 `footprint`，整轮使用相同进程和计量口径。需要电池读数，不适用于无电池设备。
3. 从第 0 秒起每半小时采样一次，至少到第 28800 秒。用系统电池读数和已授权的性能工具填写实际值，例如 `{"elapsed_s":1800,"battery_pct":89,"memory_mib":132.5,"playing":true,"charging":false}`。不要插值补齐漏采。设备接电或本间隔充过电，标记 `charging:true`。异常写入 `events`，例如 `{"at_s":2100,"kind":"stall"}`，类型可为 `silence/stall/restart/crash/pause/disconnect`。来电、耳机、蓝牙和断网恢复另开场次，按下方清单验收。
4. 将同一时段的 `capture.wav` 保存为单声道 16 位 PCM WAV，8–48 kHz（48 kHz 八小时约 2.76 GB）。分析按实际解码样本数计时，统计低于 −55 dBFS 且持续至少 100 ms 的静音，列出前 20 段。切歌边界的短偏移另用 `tool/audio_probe.py` 测量。
5. 退出码 `2` 表示输入或解码错误，`1` 表示发现问题（包括采样间隔超过 31 分钟、时长差超过 60 秒、短于八小时、充电或电量回升），`0` 仅表示未触发这些检查。耗电率是整机电量百分点/小时，非应用独占；内存峰值和首尾差只描述采样点。噪声、错误音频或重复片段可能不触发静音检测。合成记录不算真机通过，需结合实际试听和相同条件下的基线复核。

工具回归：`python3 -B tool/test_playback_soak.py`；短切歌探针自检：`python3 tool/audio_probe.py self-test`。

## Android 车载验收

Android Auto 已接入源码，尚未做 [Desktop Head Unit（DHU）](https://developer.android.com/training/cars/testing/dhu)、手机或实车联调。华为 HiCar 和百度 CarLife+ 尚未确认独立音乐应用准入，未接入专属入口。以下是待验项目，不是既有候选包的测试结果。

设备、安装和联调须另获授权，实车操作在停车状态进行。使用临时测试曲库，按平台分别记录构建来源、手机系统、车机型号与版本、连接方式、预期和实际结果。**系统媒体控制、独立车载入口、平台审核**分开判定；蓝牙、投屏或后台播放不能证明后两项通过。

### Android Auto

1. 对照 [Android 车载应用质量要求](https://developer.android.com/docs/quality-guidelines/car-app-quality)，先用 DHU 验证媒体入口、目录与「正在播放」，再在目标手机和实车上复测。手机先启动、车机先启动各测一次。车机首次请求可直接访问最近播放；只按偏好恢复本地曲库，不自动登录服务器或出声。无可恢复目标时，在手机选择曲库后目录应刷新；手机晚接入不得重置正在使用的队列和进度。
2. 检查空库、最近、收藏、歌单、离线，以及简中、繁中、英语、日语和跟随系统。切换语言后目录和匿名曲名更新，不打断播放。准备至少 101 首离线曲目，每层浏览至多 100 项；用唯一关键词搜索列表外的第 101 首，核对查询、按 ID 选播、搜索点播和单曲队列。另测空结果及车机实际提供的语音入口。
3. 在同一服务器的两个测试账号间切换，删除缓存或切换曲库后重试旧 ID。旧请求不得越权播放或改为联网取流；目录、搜索、队列及错误不暴露路径、服务端 ID、地址或凭据。连续选歌、手机换歌或等待中暂停、停止时，迟到的点播不得抢播。

### 华为 HiCar

[华为 HiCar 官网](https://consumer.huawei.com/cn/phones/hicar/)展示了智慧桌面上的部分音频应用，不是听澜获得准入的依据。先向华为确认独立音乐应用的申请渠道、主体和地区限制、支持的手机系统与车型、应用上架或授权条件，以及正式媒体接口、交互规范和测试方式。

获准后按指定接口复用离线目录与播放会话。在支持的组合上验证智慧桌面或厂商指定入口能独立打开听澜，核对浏览选播、播放卡片、返回和重连。语音控制以获准的能力为准，另记录审核结果。

### 百度 CarLife+

[百度 CarLife+ 开放平台](https://carlife.baidu.com/carlife/caroem/start)公开流程面向手机厂商和车企／Tier 1，不能据此认定独立音乐应用可直接集成。先向百度确认应用合作通道、立项资格、支持的客户端与车型，以及适用的 SDK 或协议、车机交互（HMI）规范和认证要求。

获准后只接入分配给应用方的接口，复用同一目录与播放会话。按约定连接方式验证应用入口、列表选播、播放页、按键回传和断连恢复；记录联调及认证结果，不能用手机投屏代替。

### 共用媒体控制与中断

- 分别从手机、系统媒体面板、蓝牙和方向盘发送可用指令。播放、暂停、上下曲、定位、停止应与手机队列一致，单次按键只执行一次。快进／快退每次 10 秒，不越过曲首和已知曲尾，暂停时定位不出声。记录车机未提供或系统未转发的指令。
- 分别从播放和暂停状态验证来电与音频焦点变化。仅中断前在播放、歌曲未变、未取消且系统允许时恢复一次。中断期间暂停、停止、换歌或输出断开不得恢复旧曲。只记录状态和进度，不采集通话内容。
- 区分车载界面断连与音频输出断开。输出断开应暂停，不转扬声器抢播；重连不得重复初始化、重复切歌或重放旧指令。

未确认准入或未通过设备验收的平台不得标为已交付。

## CarPlay Audio 验收

当前仅完成源码接入和本地检查。目录、冷启动和通话中断使用临时曲库、模拟通道及假播放器；发行规则使用合成数据。未验证真实描述文件和新 ID 的最终签名。旧包、系统蓝牙播放或账户授权均不能替代以下验收。

取得设备测试授权后，在停车状态下用测试曲库分别记录模拟器、真机和实车结果，注明构建号、iOS 版本、车机型号与连接方式。

1. 手机先启动，再连接车机；反向再测。车机先启动时仅按偏好恢复本地曲库，不出声、不读取服务器登录。手机晚接入应保留车机已选的队列和进度。无可恢复目标时，停车后用手机选择曲库，车机应随之更新。
2. 覆盖简中、繁中、英语、日语与跟随系统，检查明暗外观、空库、最近、收藏、歌单和离线。缓存缺失、解码失败或切换账号后，旧项目不得抢播或显示为选播成功。列表和系统媒体信息不得显示路径和凭据。
3. 系统「正在播放」、锁屏和方向盘分别操作，核对暂停、继续、上下曲及可用的进度控制。单次按键只触发一次，历史更新不退出播放页。车机断开再连接不重复初始化或重放旧指令；音频输出断开时检查暂停，不应转扬声器抢播。
4. 分别从播放中、已暂停状态验证来电。中断前正在播放、项目未变且系统允许时只恢复一次；系统拒绝、用户暂停、停止、切歌或输出断开时保持取消。只记录播放状态和进度，不采集通话内容。

## 真机验收清单

1. 先断网，选「本地音乐」，导入两首歌曲，从歌单播放，拖到中段后暂停。退出并重启，确认直接打开本地音乐且不自动播放，点「继续播放」核对位置、顺序和循环模式。
2. 从同一列表连续播放至少三首，先验证自然切歌和最后一首停止，再用底栏同一按钮逐个切换列表循环、单曲循环和随机播放。锁屏检查耳机切歌、拔出暂停、来电中断和手动暂停后不自动恢复。观察长时间播放的耗电和内存。
3. 对 Meting 直连与 OpenM JSON 模式，确认连接页没有默认音源控件，聚合搜索结果显示每首歌的实际来源，并按来源播放、加载歌词和封面。验证拒绝访问时停在表单、授权成功后可搜索和播放。用同一账号对照 Navidrome 网页版：打开「全部音乐」，在底部加载下一页或点「播放全部」取完其余页；打开「播放列表」对照已有歌单的曲目、顺序和数量，刷新后确认服务器更改可见。确认随机推荐、搜索和播放正常。
4. 在 Jellyfin / Emby 验证登录、搜索、封面和直接播放。用启用 OTP 的 DSM 账号连接 Audio Station，确认能读取音乐库。用有音乐库访问权的 X-Plex-Token 连接 Plex，确认能搜索歌名并拖动进度。
5. 选择 WebDAV 音乐目录，验证中文文件夹和含空格的文件名、M3U8 相对路径与重复歌曲、同名封面与 LRC、播放本目录、返回上级和下载。检查账号无权限或服务器要求重定向时的提示。
6. 切换服务，确认播放已停止、可重新选服务；默认只预填上次地址。主动选择「记住登录」后，从「已存服务器」打开并检查回填，修改地址应清除登录信息。确认忘记后不再列出该档案。下载完成后断网重启，选「本地音乐」检查已缓存曲目、歌词和歌单；删除缓存后歌词和歌单应保留。
7. 打开含重复曲目的 Navidrome 播放列表，点歌后切换「按添加时间倒序」，确认播放不中断、当前队列不变。点「播放全部」核对新队列，再选「原始顺序」与服务器对照。若菜单提示缺少添加时间，倒序应与服务器返回顺序相反。
8. 从「全部音乐」第一页最后一首开始播放，不点「加载更多」。验证进入下一页、拖动队列不打断当前歌曲、随机模式的「下一首播放」生效；请求中拔耳机应保持暂停。
9. 在单曲循环下选择「播完当前歌曲」，核对结束时暂停、队列保留。打开本机专辑和艺术家详情，清空最近播放后不要删除本机文件或续播记录。
10. 用测试账号新建临时服务器歌单，添加同一首歌两次。排序后仅移除其中一次，在网页端核对顺序；切换收藏后确认本机收藏独立。更新曲库索引，比较在线列表与本机筛选，检查清除索引不影响音频。
11. 打开带时间戳的歌词，进入沉浸模式后手动滚动、返回当前句、点按跳转。宽屏底栏切换到悬浮模式，拖到边缘再缩窄窗口，应恢复底栏且播放不断。
12. 选测试用的 Navidrome，勾选「记住登录」并成功进入。完全退出后重开，验证直达相同曲库、不自动播放。断网后可以取消连接、切到本地；关闭「我的 → 启动时打开上次服务」后，重开应停在选择页。
13. 用同一服务的两个测试账号分别搜索、播放。切回原账号后确认搜索词和播放历史不混用；重启应显示进度且不出声。点「继续播放」并检查当前曲目、模式、后续切歌。用 Navidrome 或 Subsonic 验证「最近添加」与网页端一致。
14. Mac 播放时验证空格暂停、⌘ 加方向键切歌和调音量、⌘ + Shift + M 恢复静音前音量。输入带空格的歌名时应能正常输入，不影响音乐。

个人服务器和设备实测、TestFlight 及正式发行尚未完成。Android Auto 与 CarPlay Audio 已接入源码，设备验收见上文；华为 HiCar 和百度 CarLife+ 独立入口均待厂商确认。桌面安装包需分别记录原生构建、启动和设备验收结果。
