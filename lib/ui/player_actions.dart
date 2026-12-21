part of 'now_playing.dart';

bool _phoneLayout(BuildContext context) =>
    !isDesktopPlayer(context) && MediaQuery.sizeOf(context).shortestSide < 600;

Future<void> _showActions(
  BuildContext context,
  Player player,
  Library library,
  Gateway gateway, {
  bool timerOnly = false,
}) => showModalBottomSheet<void>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  backgroundColor: context.colors.surface,
  builder: (context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: ListenableBuilder(
        listenable: Listenable.merge([player, library]),
        builder: (context, _) {
          final labels = context.labels;
          final song = player.current;
          if (song == null) {
            return ListTile(
              title: Text(labels.empty),
              trailing: const CloseButton(),
            );
          }
          final liked =
              song.source == MusicSource.local && library.favorite(song);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!timerOnly) ...[
                ListTile(
                  title: Text(
                    song.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${labels.origin(song.source)} · ${labels.options}',
                  ),
                  trailing: SongMenu(
                    song,
                    library,
                    player,
                    gateway: gateway,
                    key: ValueKey(song.key),
                  ),
                ),
                if (song.source == MusicSource.local)
                  ListTile(
                    leading: Icon(
                      liked
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      color: liked ? context.colors.primary : null,
                    ),
                    title: Text(liked ? labels.unlike : labels.like),
                    onTap: () {
                      library.toggleFavorite(song);
                      Navigator.pop(context);
                    },
                  ),
                ListTile(
                  key: const ValueKey('player-audio-quality'),
                  leading: const Icon(Icons.graphic_eq_rounded),
                  title: Text(labels.quality),
                  onTap: () => showAudioQuality(context, player),
                ),
                ListTile(
                  leading: const Icon(Icons.cast),
                  title: Text(labels.output),
                  onTap: () =>
                      _outputs(context, player, library, gateway, song),
                ),
                if (Platform.isIOS)
                  const ListTile(
                    title: Text('AirPlay'),
                    trailing: SizedBox.square(
                      dimension: 48,
                      child: UiKitView(viewType: 'app.openm/audio-routes'),
                    ),
                  ),
                if (player is QueuePlayer) const Divider(),
              ],
              if (player is QueuePlayer) _TimerChoices(player),
            ],
          );
        },
      ),
    ),
  ),
);

class _TimerChoices extends StatelessWidget {
  const _TimerChoices(this.player);
  final QueuePlayer player;

  @override
  Widget build(BuildContext context) {
    final labels = context.labels;
    final status = labels.status(player);
    void set({int? minutes, bool afterTrack = false}) {
      if (player.current != null) {
        player.setSleepTimer(
          duration: minutes == null ? null : Duration(minutes: minutes),
          afterTrack: afterTrack,
        );
      }
      Navigator.pop(context);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.bedtime_outlined),
          title: Text(labels.timer),
          subtitle: status == null ? null : Text(status),
        ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            for (final n in [15, 30, 45, 60])
              OutlinedButton(
                onPressed: () => set(minutes: n),
                child: Text(labels.minutes(n)),
              ),
          ],
        ),
        ListTile(
          leading: const Icon(Icons.music_note_rounded),
          title: Text(labels.after),
          onTap: () => set(afterTrack: true),
        ),
        if (status != null)
          ListTile(
            leading: const Icon(Icons.timer_off_outlined),
            title: Text(labels.cancelTimer),
            onTap: () => set(),
          ),
      ],
    );
  }
}
