<h1 align="center">
  <img src="macos/Runner/Assets.xcassets/TinglanIcon.appiconset/app_icon_128.png" width="48" align="absmiddle" alt="Tinglan music note and wave logo">
  Tinglan · 听澜
</h1>

<p align="center">
  <strong>Play your own music offline or stream it from your NAS.</strong><br>
  An open-source music player for desktop and mobile · <a href="README.md">简体中文</a>
</p>

<p align="center">
  <strong><a href="#downloads">Download</a></strong> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#build-from-source">Build</a> ·
  <a href="#contribute">Contribute</a>
</p>

![A Navidrome library on desktop and the dark Now Playing screen on mobile](docs/preview/overview.webp)

<p align="center">
  <a href="docs/preview/desktop.webp">Desktop</a> ·
  <a href="docs/preview/services.webp">Sources</a> ·
  <a href="docs/preview/search.webp">Search</a> ·
  <a href="docs/preview/player.webp">Player</a><br>
  <sub>Rendered with Tinglan’s Flutter widgets using sample tracks and playback data.</sub>
</p>

## Quick start

**No Tinglan account or server required.** All you need to try the player is one audio file.

1. On the [source picker](docs/preview/services.webp), choose **本地音乐** (Local Music). This opens the offline library.
2. To switch from Simplified Chinese to English, open **我的 → 语言 → English**. Some controls still appear in Chinese, so the steps below include their labels.
3. On the home screen, choose **导入本地音乐** (Import local music). Select one or more files, such as MP3, FLAC or M4A, then tap a track to play it. Tinglan keeps an offline copy. Removing that copy leaves the original file intact.

### Connect your music server

Choose a service on the first screen or open **Settings → Switch Music Service**. Enter the final HTTPS address and select **连接** (Connect). If you chose **测试连接** (Test connection) first, select **进入** (Enter) after the test succeeds.

- **Navidrome or Subsonic:** use the server URL, username and password.
- **Jellyfin or Emby:** use the server root or reverse proxy path without `/web` and sign in with your server account.
- **Synology Audio Station:** use the DSM address and an account with Audio Station access. Enter a one-time code if required.
- **Plex:** use your Plex Media Server address and `X-Plex-Token`, not your plex.tv password.
- **WebDAV:** point to your music folder. Browse subfolders or open M3U and M3U8 playlists. Leave both login fields blank for anonymous access.

**Meting** is optional. Bring your own compatible HTTPS endpoint and any required client token. The server can search NetEase Cloud Music, QQ Music, Qishui Music and KuGou Music in one request. Each result shows its source. Tinglan includes no online catalog or subscription. Playback and downloads depend on your access rights.

## Make the most of your library

- **Find tracks you’ve missed.** Clear the search box, open **私人音乐库 · 规则歌单与统计** and choose **新建规则歌单**. Name the playlist, enter an artist and select **未播放** (Unplayed). The list updates based on playback history on this device.
- **Search local files and your server together.** Select **同步曲库 → 开始同步** in the server’s song list or WebDAV root. In Search, choose **本机与索引**. The index stores metadata, not audio. Cache songs separately before going offline.
- **Pick up where you left off.** Search the queue and move a track to play next without interrupting the current song. Tinglan reopens your last source by default but waits for you to press **Resume**. To resume online tracks, reconnect to the same account.
- **Follow the lyrics.** Import a timestamped LRC file and tap a line to jump to it. At bedtime, set the sleep timer to stop after the current song, even on repeat.

## Downloads

[GitHub release · v0.2.0](https://github.com/foqianyilishazi/tinglan/releases/tag/v0.2.0) · [SHA-256 checksums](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/SHA256SUMS) · [Release notes in Chinese](docs/release-0.2.0.md)

| Download | Before you install |
| --- | --- |
| [Windows x64 · EXE](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/Tinglan-0.2.0.11-windows-x64-setup.exe) | Unsigned. Requires the Microsoft Visual C++ x64 runtime. |
| [Ubuntu 24.04 amd64 · DEB](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/Tinglan-0.2.0%2B11-amd64.deb) | Install with `apt`. Other Linux distributions are unverified. |
| [macOS 12+ · ZIP](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/OpenM-0.2.0-macos-universal-local-adhoc.zip) | Apple Silicon and Intel. Ad hoc signed, not notarized. |
| [Android ARM64 · APK](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/OpenM-0.2.0-android-arm64-unsigned.apk) | **Unsigned.** Sign it yourself before installing. |
| [iOS arm64 · IPA](https://github.com/foqianyilishazi/tinglan/releases/download/v0.2.0/OpenM-0.2.0-ios-arm64-unsigned.ipa) | **Unsigned.** Supply matching entitlements and provisioning profiles, then sign the app and its embedded components. |

Verify the original download against the checksums before installing or signing it. **If you use the Android v0.1.7 debug build, do not uninstall it or clear its data.** It has no export option, and a new signing key cannot update that installation in place.

If your version supports backups, use **Settings → 备份与恢复 → 导出备份** before upgrading. Store the unencrypted `.tinglan` file somewhere safe outside the app. It includes local audio, not downloaded caches or server credentials.

## Build from source

The project uses Flutter 3.38.5 (Dart 3.10.4) and stable Rust with Cargo. Install the Rust target and native tools for your platform. On macOS, install Xcode and CocoaPods, then run:

```sh
git clone https://github.com/foqianyilishazi/tinglan.git
cd tinglan
flutter pub get
flutter devices
flutter run -d macos
```

For another platform, replace `macos` with a device ID from `flutter devices`. The [Flutter build hook](hook/build.dart) compiles the Rust core automatically. Some files use the project name `OpenM`.

## Contribute

- [Report an issue](https://github.com/foqianyilishazi/tinglan/issues) with your OS, Tinglan version, music source, steps and expected result. Remove private addresses, account details and tokens from screenshots and logs. Don’t upload music or backups.
- Help improve the [interface translations](lib/core/l10n.dart) or document a server setup you’ve tried. A correction to a single label is welcome.
- For code changes, include a focused test or steps to verify the result. Run `flutter test --no-pub` from the repository root and `cargo test --locked` from `rust/`. Discuss new integrations in an issue before opening a large pull request.

Further reading in Chinese: [User guide](docs/guide.md) · [Build targets](docs/guide.md#平台构建) · [Tests](docs/guide.md#验证) · [Meting protocol](docs/gateway.md) · [FAQ](SUPPORT.md)

[MIT License](LICENSE) · Copyright (c) 2026 foqianyilishazi. Keep the copyright and license notices when redistributing. Third-party dependencies retain their own licenses.
