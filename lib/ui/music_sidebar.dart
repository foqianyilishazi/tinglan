import 'package:flutter/material.dart';

import '../core/l10n.dart';
import 'server_library.dart';
import 'style.dart';

const musicTabs = [
  ('首页', Icons.home_outlined, Icons.home_rounded),
  ('搜索', Icons.search_rounded, Icons.search_rounded),
  ('音乐库', Icons.library_music_outlined, Icons.library_music_rounded),
  ('我的', Icons.person_outline_rounded, Icons.person_rounded),
];

const localSections = [
  ('全部音乐', Icons.music_note_rounded),
  ('我喜欢', Icons.favorite_outline_rounded),
  ('已缓存', Icons.download_done_rounded),
  ('歌单', Icons.queue_music_rounded),
];

List<(String, IconData, IconData)> localizedMusicTabs(AppStrings l10n) => [
  (l10n.tabHome, Icons.home_outlined, Icons.home_rounded),
  (l10n.tabSearch, Icons.search_rounded, Icons.search_rounded),
  (l10n.tabLibrary, Icons.library_music_outlined, Icons.library_music_rounded),
  (l10n.tabMine, Icons.person_outline_rounded, Icons.person_rounded),
];

List<(String, IconData)> localizedLocalSections(AppStrings l10n) => [
  (l10n.localAllMusic, Icons.music_note_rounded),
  (l10n.localFavorites, Icons.favorite_outline_rounded),
  (l10n.localCached, Icons.download_done_rounded),
  (l10n.localPlaylists, Icons.queue_music_rounded),
];

/// A single, scrollable navigation column; library content stays mounted
/// when resizing across the desktop breakpoint.
class MusicSidebar extends StatelessWidget {
  const MusicSidebar({
    super.key,
    required this.page,
    required this.sections,
    required this.selected,
    required this.localPage,
    required this.onPage,
    required this.onServer,
    required this.onLocal,
  });

  final int page;
  final List<ServerSection> sections;
  final ServerSection selected;
  final int localPage;
  final ValueChanged<int> onPage;
  final ValueChanged<ServerSection> onServer;
  final ValueChanged<int> onLocal;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tabs = localizedMusicTabs(l10n);
    final locals = localizedLocalSections(l10n);
    final roomy = MediaQuery.sizeOf(context).width >= 960;
    final colors = context.colors;
    Widget tab(int i) => _Entry(
      tabs[i].$1,
      page == i ? tabs[i].$3 : tabs[i].$2,
      page == i,
      () => onPage(i),
    );
    return Material(
      color: colors.surfaceContainerHigh,
      child: SizedBox(
        width: roomy ? 210 : 178,
        child: CustomScrollView(
          primary: false,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                roomy ? 16 : 10,
                24,
                roomy ? 16 : 10,
                0,
              ),
              sliver: SliverList.list(
                children: [
                  const Padding(
                    padding: EdgeInsets.only(left: 12, bottom: 28),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Wordmark(size: 34),
                    ),
                  ),
                  tab(0),
                  tab(1),
                  const SizedBox(height: 18),
                  TextButton(
                    onPressed: () => onPage(2),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onSurfaceVariant,
                      alignment: Alignment.centerLeft,
                      minimumSize: const Size(48, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            tabs[2].$1,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded, size: 16),
                      ],
                    ),
                  ),
                  if (sections.isNotEmpty)
                    for (final section in sections)
                      _Entry(
                        section.label,
                        section.icon,
                        page == 2 && selected == section,
                        () => onServer(section),
                      )
                  else
                    for (final (index, item) in locals.indexed)
                      _Entry(
                        item.$1,
                        item.$2,
                        page == 2 && localPage == index,
                        () => onLocal(index),
                      ),
                ],
              ),
            ),
            SliverFillRemaining(
              hasScrollBody: false,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: roomy ? 16 : 10,
                    vertical: 18,
                  ),
                  child: tab(3),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry(this.label, this.icon, this.selected, this.onTap);
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(12);
    return Semantics(
      button: true,
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: selected ? colors.primary.withValues(alpha: .12) : null,
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 21,
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected ? colors.primary : colors.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
