# 听澜 · OpenM

<img src="assets/brand/tinglan.png" width="88" alt="听澜的浪花音符图标">

听澜是使用 Flutter + Rust 开发的个人音乐播放器。**首次选择音乐服务，下次默认打开上次的服务**，不会自动播放。可直连已有服务，也能离线使用本地曲库，无需注册听澜账号。

[听澜Music 技术支持](SUPPORT.md) · [问题反馈](https://github.com/foqianyilishazi/tinglan/issues) · [MIT 许可证](LICENSE)

**[下载听澜 v0.2.0](https://github.com/foqianyilishazi/tinglan/releases/tag/v0.2.0)**（构建号 11） · [更新内容与五端安装指南](docs/release-0.2.0.md) · [构建与交付记录](docs/delivery.md)

GitHub 版的 Android APK 和 iOS IPA **均未签名，不能直接安装**。使用 Android v0.1.7 调试版的用户请保留原安装，不要卸载或清除数据。macOS 通用包仅做本地临时签名，未公证；Windows 安装程序未签名。

## 界面预览

在手机上选择 Meting，即可同时搜索网易云、QQ 音乐、汽水音乐和酷狗音乐。每首歌下方都会标明来源。

<p align="center">
  <a href="docs/preview/services.webp"><img src="docs/preview/services.webp" width="32%" alt="手机端：选择本地音乐或在线服务"></a>
  <a href="docs/preview/search.webp"><img src="docs/preview/search.webp" width="32%" alt="手机端：Meting 搜索晚风，按歌曲标注四个音源"></a>
  <a href="docs/preview/player.webp"><img src="docs/preview/player.webp" width="32%" alt="手机端：深色播放页的封面、进度和歌词"></a>
</p>

在桌面端浏览 Navidrome 曲库时，可以直接用底部播放栏切歌。

[![桌面端：Navidrome 首页、音乐库侧栏、随机推荐和底部播放栏](docs/preview/desktop.webp)](docs/preview/desktop.webp)

以上界面由当前版本的 Flutter 组件渲染，曲目和播放状态为示例数据。点击图片可查看大图。

<details>
<summary>更多旧版界面示例</summary>

[在线续播](docs/tinglan-resume.png) · [手机首页](docs/tinglan-resume-phone.png) · [桌面播放页](docs/tinglan-player-desktop.png) · [手机播放页](docs/tinglan-player-phone.png) · [桌面播放栏](docs/mode-desktop.png) · [Meting 搜索](docs/tinglan-search.png) · [本地导入](docs/tinglan-empty.png)（Flutter 渲染，示例数据）

</details>

## 选择音乐来源

[启动动效预览](docs/tinglan-drift.mp4) · [漂流开场](docs/tinglan-launch.png) · [夜间开场](docs/tinglan-launch-night.png)

打开听澜时，水波托起音符标志，首次进入「选择音乐来源」。轻触开场可跳过动画；启用系统「减少动态效果」时不等待动画。若曲库或音频服务尚未就绪，会先显示准备提示。切换音乐服务、从后台返回不会重播开场。

手机上轻点九宫格唱片，桌面端从海面上的「本地音乐」或下方八个在线服务中选择。右上角的视图按钮可切换为[文字列表](docs/tinglan-list.png)，窄屏大字下自动改为单列。通过顶部切换按钮或「我的 → 切换音乐服务」可回到这里。

**启动时打开上次服务**：默认开启，可在「我的」关闭。从 0.1.3 或更早版本升级的在线配置需要手动进入一次，例如「已存服务器 → Navidrome → 连接」。只点「测试连接」不会改变启动目标。

- 上次使用本地音乐：直接进入本地曲库，不联网。公开 Meting 或匿名 WebDAV：按原配置尝试连接。
- 上次勾选「记住登录」并成功进入：用系统安全存储中的登录连接同一个服务器。不记住登录时，直接打开该地址的填写页，不会改用同地址的其他已存账号。上次使用了动态验证码时仍需输入新验证码。
- 听澜会在开场时尝试恢复上次的服务。连接就绪后，开场结束便直接进入主页。若仍在连接，可点「选择其他服务」。连接失败时会打开对应表单，能重试或返回改选，不会反复尝试。主动切换后若未选新服务，下次启动仍停在选择页。

[桌面版布局预览](docs/openm-services-desktop.png) · [iPhone SE 浅色](docs/openm-services-iphone.png) · [iPhone SE 深色](docs/openm-iphone-se-dark.png)

| 选择 | 如何连接 | 进入后 |
| --- | --- | --- |
| Meting | 填可信的 HTTPS 域名或 `/api` 地址，按需填写客户端访问 Token。连接时试搜「音乐」。 | 聚合搜索，结果逐首标注音源。 |
| Subsonic / Navidrome | 填 HTTPS 服务地址（可含子路径）、用户名和密码。客户端通过 Subsonic `ping` 验证。 | 从[首页](docs/navidrome-home-phone.png)进入全部音乐、播放列表、我的收藏、专辑或艺术家。 |
| Jellyfin / Emby | 填 HTTPS 根地址或反向代理子路径，不加 `/web`。输入用户名和密码，无密码账号可留空密码。 | 全部音乐、账号可见的播放列表、随机推荐和搜索。 |
| Audio Station | 填群晖 DSM 的 HTTPS 地址及有 Audio Station 权限的账号和密码。启用两步验证时再填动态验证码（OTP）。 | 全部音乐、随机推荐、搜索；DSM 提供 Playlist 接口时可打开已有歌单。 |
| Plex | 填 Plex Media Server 的 HTTPS 地址和 `X-Plex-Token`，不是 plex.tv 网页地址和账号密码。 | 跨音乐分区浏览全部歌曲，查看音频播放列表、随机推荐、按歌曲标题搜索。更换 Token 后需重新搜索在线歌曲。 |
| WebDAV | 填 HTTPS 音乐目录地址（如 `https://nas.example.com/dav/Music/`）。Basic 认证填用户名和密码，匿名访问则两项都留空。 | 逐层浏览音乐和 M3U/M3U8 歌单。搜索从所填目录开始，最多扫描 24 个目录、返回 100 首；未搜到时可手动浏览。 |
| 本地音乐 | 直接进入，无需账号或网络。 | 导入音频、搜索本地曲库、播放已下载的歌曲。 |

### 已存服务器与登录

- 直接点「连接」，或先「测试连接」再点「进入」。**仅测试不会保存**。进入后记住服务地址和接口模式。同类服务可点「新增服务器」添加不同地址。
- 从选择页打开「已存服务器」可重命名、忘记或选择地址。点选具体服务器会尝试填入已存登录，仍需手动连接。从服务类型进入时只预填配置，可点「填入已存登录」。
- 默认不保存登录。Android、iOS 和 macOS 可选「记住登录」，通过系统密钥存储保护账号、密码或访问令牌，不写入曲库。动态验证码（OTP）不保存，旧版 OpenM JSON 不提供此选项。保存失败可取消勾选，仅连接本次。
- 通过顶部按钮或「我的 → 切换音乐服务」停止播放、取消下载并返回选择页。只想删除登录时，填入已存登录后取消勾选再进入；「忘记服务器」或「忘记地址」会删除该配置、已存登录、该地址下各账号的本机索引、搜索历史、在线记录、在线续播和封面缓存，不删除本机歌曲、歌词与歌单。

### 服务说明

**播放与缓存**：Jellyfin、Emby、Audio Station、Plex 和 WebDAV 直连原始音频，无需另部署 OpenM 服务，不请求转码。格式须能在本机解码，拖动还取决于服务器是否支持分段读取。未缓存的歌曲需连接原服务和对应账号。协议测试使用模拟响应，实际播放仍需服务器和设备验收。

**WebDAV 选歌**：点「播放本目录」只播放当前层的歌曲，不包含子目录。按 `歌手 - 歌名.flac` 命名便于搜索；同目录可放 `歌手 - 歌名.lrc` 和同名封面，也可用 `cover.jpg` 或 `folder.jpg` 作为整张专辑的封面。客户端只读取目录和文件，不改动服务器上的内容。

**WebDAV 播放列表**：把 UTF-8 的 `.m3u` 或 `.m3u8` 文件放在音乐目录中，打开时才会读取。每行一条相对路径，如 `Pop/雨声.flac`。支持目录内的相对引用、重复曲目与原顺序；跳过外部链接、越过所选根目录的路径和不支持的格式，不当作 HLS 播放器。单个列表最多 1 MiB、20,000 首。

**Meting 直连**：在「API Token」栏粘贴访问令牌即可，带或不带 `Bearer ` 前缀都可以。客户端只发送 Bearer 令牌，不生成 OpenMusic 签名。酷狗扫码登录不能替代接口授权，请勿输入后台管理凭据。

若返回 `OPENMUSIC_AUTH_REQUIRED`，先核对地址和 Token 是否匹配、令牌是否有效，再确认服务是否启用了额外校验。**仅凭这个错误码不能判定需要签名。** 连接成功也不代表每首歌都能播放，播放和下载仍需可直接读取的 HTTPS 音频。

已有旧版 OpenM JSON 地址时，在 Meting 中勾选「使用 OpenM JSON 接口」；旧设置会自动带入，格式见下文。所有地址请直接填最终 HTTPS 入口，不附加账号、密钥、查询参数或片段。

## 服务器音乐库

界面预览（示例数据）：[首页](docs/navidrome-home.png) · [全部音乐](docs/navidrome-songs.png) · [播放列表](docs/navidrome-lists.png) · [手机歌单详情](docs/navidrome-detail.png) · [迷你播放器](docs/navidrome-mini.png) · [浅色播放页](docs/navidrome-playing.png) · [深色播放页](docs/navidrome-night.png)

Navidrome、Subsonic、Jellyfin、Emby、Audio Station 和 Plex 共用以下三个分区。桌面从左侧栏直达；手机在首页唱片下方点快捷入口，也可在「音乐库」切换。WebDAV 按目录浏览；Meting 首次从搜索开始，有在线进度时优先显示续播。

**继续播放**：重新连接同一个服务和账号后，在首页点「继续播放」才会加载歌曲。WebDAV 的入口在根目录。重启可恢复已加载的在线曲目、当前项和进度，以及循环模式或随机次序；还没加载的后续分页不包含在内。不会重用上次的临时播放地址。切换服务会停止播放并保留各自进度。

**最近播放**：在线服务按账号列出本设备最近播放成功的 50 首歌。点「全部」或顶栏的历史图标查看和清空，不影响续播或服务器记录。本地音乐另有独立历史。使用 Meting 或 Plex 时更换访问令牌会切到新的记录。

**最近添加**：Navidrome / Subsonic 首页点「最近添加」，按服务器入库顺序浏览专辑。未打开时不额外请求专辑列表。原来的「专辑」入口仍按名称浏览。

**搜索历史**：每个服务、账号和音源分别保留最近 12 个主动提交的关键词。点历史或建议词只回填，不发送搜索请求；可逐个删除或清空。本地搜索边输入边筛选，提交时才记录。

**随心听**：左右轻扫唱片或点播放按钮旁的箭头浏览本批推荐。点「播放」从选中歌曲开始，点「换一批」只刷新推荐，不会改动正在播放的队列。推荐不是全部曲库，推荐为空或加载失败时仍可打开曲库和搜索。

- **全部音乐**：与关键词搜索一样，每页请求 100 首。点单曲立即从已加载的列表开始，接近队尾时自动追加下一页；队列数量后的 `+` 表示还有后续页。点「加载更多」可继续浏览。点「播放全部」则先取完剩余页，准备期间可取消，不替换原队列。
- **播放列表**：显示当前账号可见的服务器歌单。可逐首播放或「播放全部」，默认保留原顺序与重复曲目。在其他设备改过歌单后，点右上角刷新。浏览和排序不会改动服务器，也不会自动复制成本机歌单。
- **本机**：在「音乐库 → 本机 → 歌单」新建或编辑听澜本地歌单，也可以查看本地音乐、收藏和下载缓存。把在线歌曲加入本地歌单不会改动服务器上的列表。

若推荐正常但「全部音乐」为空，请核对账号的曲库权限，使用 Navidrome / Subsonic 时还要核对服务器是否支持 `search3` 空查询分页。若只有某张歌单缺失，请用同一账号在服务器端确认它是否可见，再刷新「播放列表」。

### Navidrome / Subsonic 的收藏、歌单与曲库索引

- **收藏**：在歌曲「⋮」中选「收藏到服务器」，宽屏也可直接点歌曲旁的心形。在「我的收藏」里查看或取消收藏，与本机收藏分开。
- **歌单**：在[播放列表](docs/navidrome-playlists.png)点「＋」新建，从歌曲菜单选「加入服务器歌单」。仅对当前账号拥有且未标记只读的歌单提供管理入口。删除歌单或移除歌曲需确认；移除的是选中的那一次收录，不删除音频。若写入中途断网，先刷新确认结果再操作，避免重复添加。
- **专辑与艺术家**：点「专辑」浏览，或从「艺术家」进入该艺术家的[专辑详情](docs/navidrome-album.png)，可直接播放整张专辑。
- **本机快筛**：「全部音乐 → 同步曲库（云朵图标）→ 开始同步」。按歌名、艺术家、专辑筛选，输入时不向服务器发送关键词。每次更新都要分页读取全库元数据，只增量写入变化的曲目，不下载音频。取消或失败保留上次结果。索引按配置与账号隔离，点垃圾桶可单独清除当前账号的索引。不同步也可以直接浏览在线曲库。

## 歌单内排序

本机、服务器以及 WebDAV 的 M3U/M3U8 歌单都支持「歌单内搜索」。按歌名、歌手、专辑筛选当前歌单，不向服务发搜索请求，也不写搜索历史。点「播放结果」才用筛选结果替换队列。取消筛选恢复完整列表和所选排序。

打开[歌单详情](docs/navidrome-detail.png)，点「播放全部」旁的排序图标。电脑显示[右侧面板](docs/playlist-sort-desktop.png)，手机显示[底部菜单](docs/playlist-sort-phone.png)。可按**添加时间、歌曲名、专辑名、艺术家**正序或倒序排列，也可按**音轨号**排列。选「原始顺序」即可还原。

- 本机歌单分别记住排序。服务器歌单和 WebDAV 的 M3U/M3U8 歌单按服务、账号和歌单分别记在本机，不写回服务器。刷新、重新连接或从首页「最近歌单」播放时都会沿用所选排序。忘记服务器会同时清除该服务器的排序偏好。
- 如果服务器没有提供每首歌曲**加入这个歌单**的时间，菜单会提示：时间正序沿用歌单原序，倒序则反转原序，不以歌曲入库时间代替。
- 音轨号按碟号、曲号依次排列。缺少曲号的歌曲排在最后，整张歌单都没有曲号时该选项不可用。早先导入的本机歌曲可重新导入原文件，补读已有的音轨标签。
- 切换排序不会打断播放或重排当前队列。重新点歌或点「播放全部」时，按屏幕上的顺序生成队列，重复曲目会保留。

## 从源码运行

在项目根目录执行以下命令。当前工程使用 Flutter 3.38.5 / Dart 3.10.4、Rust stable 和 Cargo；`flutter`、`dart`、`cargo` 应在构建进程的 `PATH` 中。

```sh
flutter doctor -v
rustup target list --installed
flutter pub get
flutter devices
flutter run -d macos  # 或把 macos 换成 flutter devices 列出的设备 ID
```

首次编译需要下载依赖。请先确认已安装**开发机和目标设备**的 Rust 标准库及平台构建工具。缺少目标时，可自行执行 `rustup target add <目标三元组>`。Flutter 会通过 `hook/build.dart` 调用 `cargo build --locked --lib --release` 并打包动态库，调试构建也一样，无需手动复制库或生成桥接代码。

个人构建可给 `flutter run` 或 `flutter build` 追加 `--dart-define=OPENM_DEFAULT_METING_URL=https://music.example.org/api` 预填 Meting 地址。请替换示例域名；该值包含在应用包中，不要写入 Token 或其他凭据。

## 本地曲库与播放

选择「本地音乐 → 导入本地音乐」可多选文件，重复项会跳过。导入会占用一份应用内存储空间，移除只删除副本。选择器接受 MP3、M4A、FLAC、WAV、AAC、OGG、Opus、AIFF；能否解码和拖动取决于系统及音频后端。

打开「音乐库」（连接服务器曲库时先选「本机」）：

- **全部**：可按专辑或艺术家浏览、点歌或播放全部。同名专辑按艺术家区分。本机「最近播放」仅列本地和已缓存歌曲，重复播放会移到最前；清空历史不影响歌曲、收藏和续播。
- **歌单**：从歌曲菜单添加本地或在线歌曲，不必先下载。可在「已缓存」管理下载，在「我的」查看缓存大小。删除缓存保留歌单与已存歌词。
- **歌词**：点底栏歌曲信息展开播放器，可点时间歌词定位。本地支持导入 UTF-8 的 LRC/TXT，在线歌词自动保存。

### 音质与曲间衔接

在完整播放页打开「音质与音量均衡」。手机从右上角「…」进入，宽屏可直接点均衡器图标。

- **曲间交叉淡化**：Android、iOS 和 macOS 上，关闭 ReplayGain 后可设为 1–10 秒，设为 0 秒关闭。适用于顺序播放中相邻的本机或已缓存歌曲。曲目过短、缓存路径在预载时改变，或已设置「播完当前歌曲」时，不提前播放下一首。
- **播放与暂停渐变**：只影响手动暂停和继续。撤销暂停或淡入结束后，播放器按当前进度安排曲间衔接。这两项设置仅本次使用。
- **ReplayGain**：根据歌曲或专辑的增益标签调整播放音量，不改动音量滑块。支持的本地 WAV 还可以单独调节低、中、高频，切歌后重置，不改写原文件。

### 桌面快捷键

在主界面或完整播放页按空格播放或暂停，⌘ + ← / → 切歌，⌘ + ↑ / ↓ 每次调整 5% 的应用音量，⌘ + Shift + M 静音或恢复。在 Windows / Linux 上用 Ctrl 代替 ⌘。输入文字时不触发播放快捷键。可从「我的 → 播放快捷键」查看，不改变系统音量。

### 队列、睡眠与续播

- 从底栏或完整播放页打开「播放队列」。点放大镜，按歌名、歌手或专辑查找，也可叠加「仅看离线歌曲」。只查已加载的歌曲，不请求服务器搜索，也不写入搜索历史。`2 / 100+` 表示已加载 100 首，匹配 2 首，后面还有分页。
- 搜索结果左侧是原队列序号。点歌从该位置播放，不会把队列换成搜索结果。点「定位当前歌曲」退出筛选并回到正在听的歌；在完整队列里可以拖动排序。
- 已在队列里的歌，点该行的「⋮ → 移到下一首」，只移动选中的那一次，不添加副本，也不打断当前播放。随机模式只改本轮播放顺序，列表位置不变。单曲循环和「播完当前歌曲」仍优先。想另加一首，在曲库的歌曲菜单选「下一首播放」或「添加到队列」。
- 点「⋮ → 从队列移除」不改原歌单。移除最后一首或点「停止并清空」时需要确认。确认后停止播放并清除当前队列的续播进度，保留歌曲、歌单和播放历史。
- 在完整播放页点「睡眠定时」，选择 15、30、45、60 分钟后暂停，或「播完当前歌曲」。后者优先于循环，手动切歌会取消。可随时「取消定时」。
- 重启后选「本地音乐 → 继续播放」，恢复离线队列、当前项、进度和模式，包括随机轮次中的位置。混合队列跳过未缓存的歌曲；若当前曲目已移除，不显示续播。正常播放时每 15 秒记录一次进度，暂停、拖动或退到后台时也会保存。已播放的歌曲进入缓冲后，仍会保存进度。
- 来电或其他应用打断播放时，听澜会暂停。只有中断前正在播放、系统允许恢复且仍是原来的队列项，才会自动继续。手动暂停、耳机断开、切歌或停止都会取消原来的自动恢复。
- 已知时长且下一首为在线歌曲时，播放器会尝试在前一首结束前 12 秒解析地址，不预下载音频。加载遇到暂时性网络故障时重试一次；如遇来电，尚未执行的重试会等到允许恢复时再进行。自然切歌仍失败时最多连续跳过两项。手选歌曲、单曲循环及授权失败不会自动跳过。
- 在完整播放页右上角打开[沉浸歌词](docs/tinglan-lyrics.png)。有时间标记时逐句跟随，点歌词跳转，手动滚动后可点「回到当前句」。返回先退出沉浸模式。
- 宽屏底栏在时长已知时可以拖动进度，松开后跳转。手机点歌名展开完整播放页再拖动。
- 桌面窗口宽度达到 760 逻辑像素时，从底栏打开[悬浮迷你播放器](docs/tinglan-floating.png)。可在应用内拖动、切歌和停靠，缩窄窗口会自动回到底栏。它不是系统置顶窗口。

[桌面播放页](docs/tinglan-player-desktop.png) · [手机播放页](docs/tinglan-player-phone.png) · [编辑播放队列](docs/tinglan-queue.png) · [睡眠定时](docs/tinglan-sleep.png)

播放页背景随封面配色变化。高对比度使用纯色，启用「减少动态效果」时直接换色。源文件信息取自本地、WebDAV 文件扩展名或 Navidrome / Subsonic 返回的格式与码率。无可靠数据时不显示，源文件信息不代表实际解码输出。

### Android 车载播放

- **Android Auto（源码已接入，待车机验收）**：停车后先在手机选择曲库。车机先启动时，仅在允许直达上次本地曲库时恢复，不自动登录服务器或播放。打开手机不会重置车机已选的队列。
- 在「最近」「收藏」「歌单」「离线」选歌，每层最多 100 项。收藏、歌单限本地；服务器仅列当前账号已缓存的可用曲目。支持搜索的车机可按曲名、艺术家或专辑搜索整个离线曲库，最多返回 100 项。选中浏览列表之外的结果时只播放该曲。
- **华为 HiCar、百度 CarLife+（专属入口均待确认）**：如果手机系统把媒体指令转给听澜，可控制当前播放。上下曲、定位、快进和快退（每次 10 秒）等取决于车机和播放状态。能操作媒体键或投屏不代表车机有听澜图标、目录或语音点播。见[分平台验收清单](docs/delivery.md#android-车载验收)。

### iPhone 与 CarPlay（源码已接入，待设备验收）

- 停车后先在 iPhone 上选择曲库。车机先启动时，只有开启「启动时打开上次服务」且上次选择本地音乐，才会直接打开本地曲库；不会自动播放、登录服务器或弹出登录框。
- 车机提供「最近」「收藏」「歌单」「离线」，只列出当前会话可离线播放的内容。收藏和歌单限本地曲库；服务器歌曲须先在手机上登录对应账号并缓存。切换服务或账号后旧列表失效。
- 点歌成功后进入系统「正在播放」。车机和手机共用队列与进度，打开手机不会重新开始播放。是否显示切歌、定位等控件取决于当前曲目和车机。来电由 iOS 处理，恢复规则同上。

旧版安装包不包含本次接入。新标识的签名、模拟器、真机与实车检查见[交付记录](docs/delivery.md#carplay-audio-验收)。

## 切换播放模式

在[手机底栏](docs/navidrome-mini.png)或[桌面底栏](docs/mode-desktop.png)点模式图标（顺序播放时为向右的直箭头），每点一次切换一种模式。它和完整播放页的按钮同步，不会重播当前歌曲。

**顺序播放 → 列表循环 → 单曲循环 → 随机播放 → 顺序播放**

- 顺序播放到最后一首停下，列表循环则回到第一首。单曲循环只影响自然播完，仍可手动切歌。
- 随机播放不会打乱歌单或队列的显示顺序。多首曲目时，每轮走遍每个位置一次，换轮不连续播放同一位置；按「上一首」可回听刚才的曲目。歌单里重复添加的歌曲各占一个位置。

## 平台构建

在配置好以下工具链的 Apple Silicon Mac 上，可用 `bash tool/build-client.sh` 一次构建 macOS DMG 与 ZIP、Android ARM64 APK、iOS 未签名和模拟器 ZIP。详见[调试包重建与校验](docs/delivery.md#重建调试包)。

| 目标 | Rust 目标示例 | 环境和命令 |
| --- | --- | --- |
| Android ARM64 | `aarch64-linux-android` | Android SDK 36、NDK 28.2.13676358、JDK 17 或 21，最低 Android API 24。`flutter build apk --debug --target-platform android-arm64` |
| iOS 15+ | `aarch64-apple-ios` | macOS、Xcode、CocoaPods。`flutter build ios --debug --no-codesign` 只验证编译；真机需在 `ios/Runner.xcworkspace` 配置自己的签名。 |
| macOS 12+ | `aarch64-apple-darwin` | Xcode、CocoaPods。`flutter build macos --debug` |
| Windows x64 | `x86_64-pc-windows-msvc` | 在 Windows 安装 Visual Studio 的「使用 C++ 的桌面开发」组件，执行 `flutter build windows --debug`。 |
| Linux x64 | `x86_64-unknown-linux-gnu` | 在 Linux 准备 Flutter 桌面依赖（GTK 3、Clang、CMake、Ninja、pkg-config）及 libmpv，执行 `flutter build linux --debug`。 |

Apple Silicon 的 iOS 模拟器使用 `aarch64-apple-ios-sim`；macOS Intel 或通用构建还需 `x86_64-apple-darwin`。Android 若另外打包 ARMv7 或 x64，需分别准备 `armv7-linux-androideabi`、`x86_64-linux-android`。以上是开发构建，不是商店发布包。

本机 `flutter build ios --simulator --debug` 还会请求 Intel 模拟器架构（`x86_64-apple-ios`）。如果只装了 ARM64 模拟器目标，先按上表完成 iOS 依赖和工程配置，再用以下命令限制本次构建架构，无需修改全局工具链：

```sh
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Debug \
  -sdk iphonesimulator -destination "generic/platform=iOS Simulator" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES BUILD_DIR="$PWD/build/ios" -quiet build
```

模拟器产物是 `build/ios/Debug-iphonesimulator/Runner.app`，不要与 `build/ios/iphoneos/Runner.app` 混用。两个目标共用 Flutter 原生库暂存目录，**同一工作区请串行构建**。Xcode 在构建和嵌入阶段都会检查原生库的目标平台。

上表的 Android 命令生成 `build/app/outputs/flutter-apk/app-debug.apk`。这份调试包的 Flutter 引擎和 Rust 核心仅针对 ARM64。可将 APK 复制到 Android 7.0 及以上的 ARM64 手机安装，或连接一台已授权 USB 调试的手机，在项目根目录执行：

```sh
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

## 兼容模式：旧版 OpenM JSON 接口

Meting 直连和 OpenM JSON 均无需选择默认音源。搜索请求不发送 `server`，由服务端聚合网易云、QQ 音乐、汽水音乐和酷狗音乐。

**聚合搜索**：主动提交时请求 `GET ?type=search&id=关键词`。每条结果必须带 `source`，兼容读取 `server`；值为 `netease`、`tencent`、`qishui` 或 `kugou`。客户端按该字段显示实际音源，并保留来源用于后续资源请求。

```json
[{"id":"42","source":"netease","name":"晨光","artist":["示例歌手"],"album":"清晨","durationMs":185000}]
```

**获取播放地址**：选中歌曲后请求 `?server=netease&type=url&id=42`，其中 `netease` 替换为该歌曲的实际来源。返回播放器可以直接读取的 HTTPS 地址，按需重新获取，不写入曲库。

**歌词**：`?server=netease&type=lyrics&id=42`，返回 `{"lyrics":"[00:01.20]第一句\n[00:03.00]第二句"}` 或纯文本歌词的 JSON 字符串；无歌词时返回 `{"lyrics":""}`。

**封面**：`?server=netease&type=pic&id=42`，返回 `{"url":"https://media.example.org/cover.jpg"}`；无封面时返回 `{"url":""}`。搜索可提供 `artworkId`/`lyricId`（兼容 `pic_id`/`lyric_id`），客户端分别使用这些编号，缺省使用歌曲 ID。

**下载**：通过 `url` 重新获取临时音频地址，流式写入应用私有临时文件；下载成功才原子替换并登记缓存。重复请求合并；失败不登记、不留下半成品。单文件上限 512 MiB，连接和流空闲超时 30 秒。音频下载与封面请求均不跟随重定向；在线播放由系统音频后端处理。封面限制 2 MiB，按显示尺寸解码，内存最多保留 12 份压缩封面。在线封面按服务和账号保存在本机，磁盘总计最多 64 MiB、512 张。7 天后再次访问尝试更新，服务暂时不可用时优先使用有效旧图。封面缓存不等于下载音频。

- 推荐明确使用 `durationMs`。兼容 `dt`（毫秒）和 `interval`（秒）；`duration`、`time` 对汽水按毫秒、另外三家按秒处理。搜索按来源和 ID 去重，最多保留 100 条有效记录。
- 网关应直接返回 HTTP 200，不跟随重定向；401/403 视为未授权。单次网关请求超时 12 秒，响应上限 1 MiB，限制不用于音频流。
- 兼容模式不附加 Meting Token。接口收到聚合关键词；播放、歌词和封面请求才收到歌曲实际来源及资源 ID，不接收本地曲库。本项目参考 [OpenMusic](https://github.com/qq01-hub/openmusic) 的音源划分，不捆绑上游服务或账号。

## 验证

```sh
dart format --output=none --set-exit-if-changed lib hook test bin
flutter analyze --no-pub
flutter test --no-pub -r expanded
(cd rust && cargo fmt --check && cargo test --locked && cargo clippy --locked --all-targets -- -D warnings)
```

完整的本机 HTTPS 回归需额外安装 Caddy。运行 `flutter test --no-pub --dart-define=OPENM_TEST_CADDY=true -r expanded` 可将四项可选测试纳入全量验证（包括 WebDAV 直连、分段读取与离线缓存），详见[部署与验收](docs/gateway.md#联调验收)。

Flutter 测试实际加载 Rust 库，使用生成的 WAV 和临时 SQLite 验证导入、去重、收藏、歌单重开、缓存删除和离线解析。四源协议测试覆盖搜索、取流、独立歌词/封面编号、下载成功、重定向拒绝及中断清理；界面测试覆盖 320 像素窄屏、宽屏、歌单操作、歌词请求竞争、队列和前后台订阅。网关上游及播放设备使用模拟实现，真实音乐内容和系统音频仍须单独验收。

以下为既有平台检查记录，当前客户端验收见[交付记录](docs/delivery.md)：

- **Android ARM64**：调试 APK 构建及签名校验通过。包内包含 Media3、媒体播放前台服务、媒体按键接收器和 Rust 动态库。APK 的 `zipalign -c -P 16 4` 检查通过，Rust 库 4 个加载段均按 16 KB 对齐。
- **macOS 和 iOS ARM64**：macOS 调试构建、iOS 无签名调试构建通过。两端包内均包含 Rust framework。三个平台的 Rust 库均已确认导出 `openm_call` 和 `openm_free`。
- **Windows 和 Linux**：仅完成 x64 Rust `cargo check`，尚未验证桌面整包；当前只提供应用内播放控件。

真机验收仍需检查：离线导入和解码、锁屏续播、耳机切歌、拔出耳机自动暂停、来电/其他音频焦点中断及恢复、弱网重试、真实服务连接与切换，以及长时间前后台切换的内存和耗电。测试通过不代表这些场景已在设备上实测。

更多说明：[产品范围](PRODUCT.md) · [设计与实现取舍](DESIGN.md)。

## 版权与许可

Copyright © 2026 foqianyilishazi

本项目采用 [MIT 许可证](LICENSE)。分发本软件的副本或实质性部分时，请保留版权声明和许可声明。第三方依赖遵循各自的许可证。
