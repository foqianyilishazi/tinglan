import 'package:flutter/material.dart';

import '../core/app_preferences.dart';
import '../core/desktop_panels.dart';
import '../core/downloads.dart';
import '../core/gateway.dart';
import '../core/l10n.dart';
import '../core/library.dart';
import '../core/releases.dart';
import '../core/service.dart';
import '../core/track.dart';
import 'appearance_settings.dart';
import 'backup_tile.dart';
import 'desktop_controls.dart';
import 'style.dart';
import 'tracks.dart';
import 'update_tile.dart';

Future<void> editGateway(BuildContext context, Library library) async {
  final l10n = context.l10n;
  final form = GlobalKey<FormState>();
  var address = library.gateway;
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.gatewayTitle),
      scrollable: true,
      content: Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('请使用可信的 HTTPS 服务。地址保存在本机，请勿填写密码或密钥。留空可关闭在线音源。'),
            const SizedBox(height: 20),
            TextFormField(
              initialValue: address,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: '网关地址',
                hintText: 'https://music.example/api',
                border: OutlineInputBorder(),
                errorMaxLines: 3,
              ),
              onChanged: (value) => address = value.trim(),
              validator: (value) =>
                  address.isNotEmpty && gatewayUri(address) == null
                  ? '请使用不含用户信息、参数和片段的 HTTPS 地址'
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) Navigator.pop(context, address);
          },
          child: Text(l10n.save),
        ),
      ],
    ),
  );
  if (result == null || !context.mounted) return;
  try {
    library.gateway = result;
    notice(context, result.isEmpty ? '已关闭在线音源' : '网关地址已保存');
  } catch (_) {
    notice(context, '保存失败，请检查存储空间');
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage(
    this.library, {
    super.key,
    this.service,
    this.onSwitch,
    this.onDownloads,
    this.desktopPanels,
  });

  final VoidCallback? onDownloads;
  final Library library;
  final ServiceProfile? service;
  final VoidCallback? onSwitch;
  final DesktopPanels? desktopPanels;

  static const _tilePadding = EdgeInsets.symmetric(horizontal: 12, vertical: 0);

  String _serviceName(ServiceProfile profile) =>
      profile.kind == ServiceKind.local
      ? profile.kind.label
      : '${profile.kind.label} · ${Uri.parse(profile.address).host}';

  String _backgroundSummary(AppPreferences prefs, AppStrings l10n) {
    final bg = prefs.backgroundColor;
    if (bg == null) return l10n.appearanceSummaryDefault;
    for (final preset in backgroundPresets) {
      if (preset.color == bg) return l10n.backgroundPresetLabel(preset.id);
    }
    return '${l10n.appearanceSummaryCustom} ${formatHexColor(bg)}';
  }

  void _pickLanguage(BuildContext context, AppPreferences prefs) {
    final l10n = context.l10n;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.languageTitle),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final lang in AppLanguage.values)
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                title: Text(l10n.languageLabel(lang)),
                trailing: prefs.language == lang
                    ? Icon(Icons.check_rounded, color: context.colors.primary)
                    : null,
                onTap: () {
                  try {
                    prefs.setLanguage(lang);
                  } catch (_) {
                    notice(context, l10n.prefSaveFailed);
                  }
                  Navigator.pop(dialogContext);
                },
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
  }

  void _shortcuts(BuildContext context) {
    final l10n = context.l10n;
    final key = Theme.of(context).platform == TargetPlatform.macOS
        ? '⌘'
        : 'Ctrl';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.shortcutsTitle),
        scrollable: true,
        content: Text(
          l10n.shortcutsBody(key),
          style: context.type.bodyMedium?.copyWith(height: 1.7),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.gotIt),
          ),
        ],
      ),
    );
  }

  Widget _startupChoice(BuildContext context, AppStrings l10n) {
    final enabled = library.resumeLastService;
    return SwitchListTile.adaptive(
      visualDensity: VisualDensity.compact,
      contentPadding: _tilePadding,
      secondary: const Icon(Icons.history_rounded),
      title: Text(l10n.resumeLastServiceTitle),
      subtitle: Text(switch ((enabled, service?.kind)) {
        (false, _) => l10n.resumeManualSubtitle,
        (true, ServiceKind.local) => l10n.resumeLocalSubtitle,
        _ => l10n.resumeOnlineSubtitle,
      }),
      value: enabled,
      onChanged: (value) {
        try {
          library.resumeLastService = value;
        } catch (_) {
          notice(context, l10n.resumeSaveFailed);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = context.prefs;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final l10n = context.l10n;
        final colors = context.colors;
        final dark = colors.brightness == Brightness.dark;
        final primaryDot = dark
            ? prefs.themePreset.darkPrimary
            : prefs.themePreset.lightPrimary;
        final canvasDot =
            prefs.backgroundColor ??
            (dark
                ? prefs.themePreset.darkSurface
                : prefs.themePreset.lightSurface);

        return ListView(
          padding: EdgeInsets.zero,
          children: [
            ListTile(
              visualDensity: VisualDensity.compact,
              contentPadding: _tilePadding,
              leading: const Icon(Icons.palette_outlined),
              title: Text(l10n.appearanceTitle),
              subtitle: Text(
                '${l10n.themeModeLabel(prefs.themeMode)} · '
                '${l10n.themePresetLabel(prefs.themePreset)} · '
                '${_backgroundSummary(prefs, l10n)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ColorPairDots(primary: primaryDot, canvas: canvasDot),
                  const SizedBox(width: 6),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => AppearanceSettingsPage(preferences: prefs),
                ),
              ),
            ),
            ListTile(
              visualDensity: VisualDensity.compact,
              contentPadding: _tilePadding,
              leading: const Icon(Icons.translate_rounded),
              title: Text(l10n.languageTitle),
              subtitle: Text(l10n.languageLabel(prefs.language)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _pickLanguage(context, prefs),
            ),
            ListTile(
              visualDensity: VisualDensity.compact,
              contentPadding: _tilePadding,
              leading: const Icon(Icons.tune_rounded),
              title: Text(l10n.playbackPrefsTitle),
              subtitle: Text(
                '${l10n.repeatModeLabel(prefs.defaultRepeatMode)} · '
                '${(prefs.lyricFontScale * 100).round()}%',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      _PlaybackLyricsSettingsPage(preferences: prefs),
                ),
              ),
            ),
            if (desktopPanels case final panels? when panels.supported) ...[
              const Divider(),
              ListenableBuilder(
                listenable: panels,
                builder: (context, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile.adaptive(
                      visualDensity: VisualDensity.compact,
                      contentPadding: _tilePadding,
                      secondary: const Icon(
                        Icons.picture_in_picture_alt_rounded,
                      ),
                      title: Text(l10n.desktopFloatingTitle),
                      subtitle: Text(l10n.desktopFloatingSubtitle),
                      value: panels.floatingPlayer,
                      onChanged: panels.setFloatingPlayer,
                    ),
                    SwitchListTile.adaptive(
                      visualDensity: VisualDensity.compact,
                      contentPadding: _tilePadding,
                      secondary: const Icon(Icons.lyrics_outlined),
                      title: Text(l10n.desktopLyricsTitle),
                      subtitle: Text(l10n.desktopLyricsSubtitle),
                      value: panels.desktopLyrics,
                      onChanged: panels.setDesktopLyrics,
                    ),
                    if (panels.desktopLyrics)
                      SwitchListTile.adaptive(
                        visualDensity: VisualDensity.compact,
                        contentPadding: _tilePadding,
                        secondary: Icon(
                          panels.lyricsLocked
                              ? Icons.lock_rounded
                              : Icons.lock_open_rounded,
                        ),
                        title: Text(l10n.desktopLyricsLockTitle),
                        subtitle: Text(l10n.desktopLyricsLockSubtitle),
                        value: panels.lyricsLocked,
                        onChanged: panels.setLyricsLocked,
                      ),
                  ],
                ),
              ),
            ],
            const Divider(),
            if (service case final profile?) ...[
              ListTile(
                visualDensity: VisualDensity.compact,
                contentPadding: _tilePadding,
                leading: const Icon(Icons.swap_horiz_rounded),
                trailing: const Icon(Icons.chevron_right_rounded),
                title: Text(l10n.switchServiceTitle),
                subtitle: Text(
                  _serviceName(profile),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: onSwitch,
              ),
              _startupChoice(context, l10n),
            ] else
              ListTile(
                visualDensity: VisualDensity.compact,
                contentPadding: _tilePadding,
                leading: const Icon(Icons.dns_outlined),
                trailing: const Icon(Icons.chevron_right_rounded),
                title: Text(l10n.gatewayTitle),
                subtitle: Text(
                  gatewayUri(library.gateway)?.host ?? l10n.gatewayUnset,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => editGateway(context, library),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
              child: Text(
                service?.kind == ServiceKind.local
                    ? l10n.privacyLocalNote
                    : l10n.privacyOnlineNote,
                style: context.type.bodySmall?.copyWith(
                  height: 1.5,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            const Divider(),
            ListTile(
              visualDensity: VisualDensity.compact,
              contentPadding: _tilePadding,
              leading: const Icon(Icons.album_outlined),
              title: Text(l10n.localMusicTitle),
              subtitle: Text(
                l10n.localMusicSubtitle(
                  library.tracks.length,
                  library.tracks.where(library.favorite).length,
                ),
              ),
            ),
            ListTile(
              visualDensity: VisualDensity.compact,
              contentPadding: _tilePadding,
              leading: const Icon(Icons.download_done_rounded),
              title: Text(l10n.downloadManager),
              onTap: onDownloads,
              trailing: onDownloads == null
                  ? null
                  : const Icon(Icons.chevron_right_rounded),
              subtitle: Text(
                library.activeDownloadCount > 0
                    ? l10n.downloadingStatus(
                        library.activeDownloadCount,
                        formatBytes(library.cacheBytes),
                      )
                    : '${formatBytes(library.cacheBytes)} · '
                          '${l10n.audioCacheSubtitle}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ListTile(
              visualDensity: VisualDensity.compact,
              contentPadding: _tilePadding,
              leading: const Icon(Icons.cleaning_services_outlined),
              title: Text(l10n.storageCleanupTitle),
              subtitle: Text(
                '${l10n.artworkCacheTitle} · ${l10n.recentHistoryTitle}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => _StorageCachePage(
                    library: library,
                    onDownloads: onDownloads,
                  ),
                ),
              ),
            ),
            BackupTile(library),
            const UpdateTile(),
            const Divider(),
            if (isDesktopPlayer(context))
              ListTile(
                visualDensity: VisualDensity.compact,
                contentPadding: _tilePadding,
                leading: const Icon(Icons.keyboard_outlined),
                title: Text(l10n.shortcutsTitle),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _shortcuts(context),
              ),
            ListTile(
              visualDensity: VisualDensity.compact,
              contentPadding: _tilePadding,
              leading: const BrandMark(size: 28),
              trailing: const Icon(Icons.chevron_right_rounded),
              title: Text(l10n.aboutTitle),
              onTap: () => showAboutDialog(
                context: context,
                applicationName: l10n.appName,
                applicationVersion: appVersion,
                applicationIcon: const BrandMark(size: 48),
                applicationLegalese: l10n.aboutLegalese,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ColorPairDots extends StatelessWidget {
  const _ColorPairDots({required this.primary, required this.canvas});

  final Color primary;
  final Color canvas;

  @override
  Widget build(BuildContext context) {
    final border = context.colors.outlineVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: canvas,
            shape: BoxShape.circle,
            border: Border.all(color: border),
          ),
        ),
        const SizedBox(width: 4),
        Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: primary,
            shape: BoxShape.circle,
            border: Border.all(color: border),
          ),
        ),
      ],
    );
  }
}

class _PlaybackLyricsSettingsPage extends StatelessWidget {
  const _PlaybackLyricsSettingsPage({required this.preferences});

  final AppPreferences preferences;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: preferences,
    builder: (context, _) {
      final l10n = context.l10n;
      final colors = context.colors;

      void update(VoidCallback action) {
        try {
          action();
        } catch (_) {
          notice(context, l10n.prefSaveFailed);
        }
      }

      return Scaffold(
        appBar: AppBar(title: Text(l10n.playbackPrefsTitle)),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            Text(
              l10n.defaultRepeatTitle,
              style: context.type.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final mode in RepeatMode.values)
                  ChoiceChip(
                    label: Text(l10n.repeatModeLabel(mode)),
                    selected: preferences.defaultRepeatMode == mode,
                    onSelected: (_) =>
                        update(() => preferences.setDefaultRepeatMode(mode)),
                  ),
              ],
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Text(
                  l10n.lyricScaleTitle,
                  style: context.type.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Text(
                  '${(preferences.lyricFontScale * 100).round()}%',
                  style: context.type.labelLarge?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            Slider(
              value: preferences.lyricFontScale,
              min: AppPreferences.minLyricScale,
              max: AppPreferences.maxLyricScale,
              divisions: 11,
              label: '${(preferences.lyricFontScale * 100).round()}%',
              onChanged: (value) =>
                  update(() => preferences.setLyricFontScale(value)),
            ),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colors.outlineVariant),
              ),
              child: Text(
                l10n.lyricPreviewLine,
                textAlign: TextAlign.center,
                style: context.type.titleMedium?.copyWith(
                  fontSize: 18 * preferences.lyricFontScale,
                  fontWeight: FontWeight.w700,
                  height: 1.45,
                ),
              ),
            ),
            const SizedBox(height: 20),
            const Divider(),
            SwitchListTile.adaptive(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 4,
              ),
              secondary: const Icon(Icons.lyrics_rounded),
              title: Text(l10n.preferImmersiveTitle),
              subtitle: Text(l10n.preferImmersiveSubtitle),
              value: preferences.preferImmersiveLyrics,
              onChanged: (value) =>
                  update(() => preferences.setPreferImmersiveLyrics(value)),
            ),
          ],
        ),
      );
    },
  );
}

class _StorageCachePage extends StatefulWidget {
  const _StorageCachePage({required this.library, this.onDownloads});

  final Library library;
  final VoidCallback? onDownloads;

  @override
  State<_StorageCachePage> createState() => _StorageCachePageState();
}

class _StorageCachePageState extends State<_StorageCachePage> {
  int? _artworkBytes;
  bool _clearingArtwork = false;

  @override
  void initState() {
    super.initState();
    _refreshArtworkBytes();
  }

  Future<void> _refreshArtworkBytes() async {
    final bytes = await widget.library.artworkCache.totalBytes();
    if (!mounted) return;
    setState(() => _artworkBytes = bytes);
  }

  Future<void> _clearArtwork() async {
    if (_clearingArtwork) return;
    setState(() => _clearingArtwork = true);
    try {
      final cleared = await widget.library.artworkCache.clearAll();
      if (!mounted) return;
      final l10n = context.l10n;
      setState(() => _artworkBytes = 0);
      notice(
        context,
        cleared > 0
            ? l10n.artworkCacheCleared(formatBytes(cleared))
            : l10n.artworkCacheEmpty,
      );
    } finally {
      if (mounted) setState(() => _clearingArtwork = false);
    }
  }

  Future<void> _clearRecentHistory() async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.clearActionConfirmTitle),
        content: Text(l10n.clearRecentHistoryConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.clear),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      widget.library.clearRecentTracks();
      notice(context, l10n.clearRecentHistoryDone);
    } catch (_) {
      notice(context, l10n.prefSaveFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.storageCleanupTitle)),
      body: ListenableBuilder(
        listenable: widget.library,
        builder: (context, _) {
          final recentCount = widget.library.recentTracks.length;
          final artworkLabel = _artworkBytes == null
              ? '...'
              : formatBytes(_artworkBytes!);

          return ListView(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 32),
            children: [
              if (widget.onDownloads != null)
                ListTile(
                  leading: const Icon(Icons.download_done_rounded),
                  title: Text(l10n.audioCacheManageTitle),
                  subtitle: Text(
                    '${formatBytes(widget.library.cacheBytes)} · '
                    '${l10n.audioCacheSubtitle}',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(context);
                    widget.onDownloads?.call();
                  },
                ),
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: Text(l10n.artworkCacheTitle),
                subtitle: Text(artworkLabel),
                trailing: TextButton(
                  onPressed: _clearingArtwork ? null : _clearArtwork,
                  child: Text(l10n.clear),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.history_toggle_off_rounded),
                title: Text(l10n.recentHistoryTitle),
                subtitle: Text(l10n.recentHistoryCount(recentCount)),
                trailing: TextButton(
                  onPressed: recentCount == 0 ? null : _clearRecentHistory,
                  child: Text(l10n.clear),
                ),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  l10n.audioCacheNote,
                  style: context.type.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
