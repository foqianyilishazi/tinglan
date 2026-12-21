part of 'shell.dart';

extension _HomeMixes on _ShellState {
  Widget _mixes() => SliverToBoxAdapter(
    child: _MixButtons(
      key: ObjectKey(widget.gateway),
      collection: db.collection(widget.gateway, widget.service),
      revision: (
        db.tracks,
        db.recentTracks,
        _recent,
        DateUtils.dateOnly(DateTime.now()),
      ),
      play: (songs, offline) {
        if (!mounted || _page != 0 || widget.gateway.server?.closed == true) {
          return;
        }
        final ready = offline
            ? songs.where((song) {
                final path = song.source == MusicSource.local
                    ? song.path
                    : db.cachedPath(song);
                return path != null && File(path).existsSync();
              }).toList()
            : songs;
        if (ready.isEmpty) return notice(context, context.l10n.offlineFileGone);
        _cancelPick();
        player.start(ready, 0);
      },
    ),
  );
}

class _MixButtons extends StatefulWidget {
  const _MixButtons({
    super.key,
    required this.collection,
    required this.revision,
    required this.play,
  });
  final PrivateCollection collection;
  final Record revision;
  final void Function(List<Track>, bool) play;
  @override
  State<_MixButtons> createState() => _MixButtonsState();
}

class _MixButtonsState extends State<_MixButtons> {
  late var mixes = widget.collection.homeMixes();
  late var offline = widget.collection.deviceSongs.take(32).toList();

  @override
  void didUpdateWidget(_MixButtons oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) {
      mixes = widget.collection.homeMixes();
      offline = widget.collection.deviceSongs.take(32).toList();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.collection.active) return const SizedBox.shrink();
    final labels = context.l10n;
    Widget mix(
      String name,
      IconData icon,
      List<Track> songs, {
      bool local = false,
    }) => TextButton.icon(
      icon: Icon(icon, size: 20),
      label: Text(name),
      onPressed: () => widget.play(songs, local),
    );
    return Wrap(
      spacing: 4,
      children: [
        if (mixes.frequent.isNotEmpty)
          mix(labels.frequentMix, Icons.repeat_rounded, mixes.frequent),
        if (mixes.rediscover.isNotEmpty)
          mix(labels.rediscoverMix, Icons.history_rounded, mixes.rediscover),
        if (offline.isNotEmpty)
          mix(
            labels.offlineMix,
            Icons.offline_pin_outlined,
            offline,
            local: true,
          ),
      ],
    );
  }
}
