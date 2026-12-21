part of 'shell.dart';

extension _HomePicks on _ShellState {
  Widget _pick(String key, String title, VoidCallback play, {String? artist}) {
    final pending = _pendingHome == key;
    return SliverToBoxAdapter(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Sleeve(key, size: 44),
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: artist == null || artist.isEmpty
            ? null
            : Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: Tooltip(
          message: pending
              ? context.l10n.cancel
              : context.l10n.playSelection(title),
          child: pending
              ? const Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox.square(
                      dimension: 32,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    Icon(Icons.close_rounded, size: 18),
                  ],
                )
              : Icon(
                  Icons.play_circle_fill_rounded,
                  color: context.colors.primary,
                  size: 32,
                ),
        ),
        onTap: pending ? _cancelPick : play,
      ),
    );
  }

  List<Widget> _localPicks() {
    final lists = db.recentLists;
    return [
      if (lists.isNotEmpty)
        SliverToBoxAdapter(child: _sectionTitle(context.l10n.recentPlaylists)),
      for (final list in lists)
        _pick('playlist:${list.id}', list.name, () {
          final songs = db
              .playlistOrder(list.id)
              .apply(db.playlistTracks(list.id));
          if (songs.isEmpty) {
            return notice(context, context.l10n.emptySelection);
          }
          db.markList(list.id);
          player.start(songs, 0);
        }),
    ];
  }

  List<Widget> _serverPicks() {
    final client = widget.gateway.server;
    if (client is! LibraryServer || client.closed) return const [];
    final lists = client.playlistsAvailable
        ? widget.gateway.history?.recentLists
        : null;
    return [
      if (lists != null && lists.isNotEmpty) ...[
        SliverToBoxAdapter(child: _sectionTitle(context.l10n.recentPlaylists)),
        for (final list in lists)
          _pick(
            'server:${list.id}',
            list.name,
            () => _playPick(client, list.id, list.name),
          ),
      ],
      if (client is CatalogServer && client.catalogAvailable) ...[
        SliverToBoxAdapter(
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _newestAlbums,
              icon: const Icon(Icons.album_outlined),
              label: Text(context.l10n.recentlyAdded),
            ),
          ),
        ),
        for (final album
            in client.catalog.newestAlbums
                .where((e) => e.songCount != 0)
                .take(3))
          _pick(
            'album:${album.id}',
            album.name,
            () => _playPick(client, album.id, album.name, album: true),
            artist: album.artist,
          ),
      ],
    ];
  }

  Future<void> _playPick(
    LibraryServer client,
    String id,
    String name, {
    bool album = false,
  }) async {
    final gateway = widget.gateway;
    final active = player;
    final request = _beginPick('${album ? 'album' : 'server'}:$id');
    final previous = active.current;
    final index = active.index;
    final playing = active.playing;
    bool valid() =>
        mounted &&
        request == _homeRequest &&
        !client.closed &&
        identical(widget.gateway, gateway) &&
        identical(player, active) &&
        identical(previous, active.current) &&
        active.index == index &&
        playing == active.playing &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    try {
      final songs = album
          ? await (client as CatalogServer).albumSongs(id)
          : await client.playlistSongs(id);
      if (!mounted || !valid()) return;
      if (songs.isEmpty) {
        if (!album) gateway.history?.updateList(id);
        notice(context, context.l10n.emptySelection);
        return;
      }
      if (!songs.every(client.owns)) throw const MusicError('歌曲不属于当前服务');
      final order = album
          ? PlaylistOrder.original
          : gateway.playlistOrders[id] ?? PlaylistOrder.original;
      if (!album) gateway.history?.markList(id, name);
      // From here the player owns cancellation, transport state and errors.
      _cancelPick();
      await active.start(order.apply(songs), 0);
    } catch (_) {
      if (mounted && valid()) notice(context, context.l10n.selectionFailed);
    } finally {
      if (mounted && request == _homeRequest) _cancelPick();
    }
  }
}
