import 'package:flutter/material.dart';

import '../playback/player.dart';
import 'style.dart';

String? sleepStatus(QueuePlayer player) {
  if (player.sleepAfterTrack) return '播完本首暂停';
  final time = player.sleepDeadline?.toLocal();
  if (time == null) return null;
  String digits(int n) => n.toString().padLeft(2, '0');
  return '${digits(time.hour)}:${digits(time.minute)} 暂停';
}

class SleepTimerButton extends StatelessWidget {
  const SleepTimerButton(this.player, {super.key});
  final QueuePlayer player;

  @override
  Widget build(BuildContext context) {
    final active = sleepStatus(player) != null;
    return IconButton(
      tooltip: '睡眠定时',
      icon: Icon(active ? Icons.bedtime_rounded : Icons.bedtime_outlined),
      color: active ? context.colors.primary : null,
      onPressed: () => showModalBottomSheet<void>(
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
              listenable: player,
              builder: (context, _) {
                final status = sleepStatus(player);
                void set({int? minutes, bool afterTrack = false}) {
                  if (player.current != null) {
                    player.setSleepTimer(
                      duration: minutes == null
                          ? null
                          : Duration(minutes: minutes),
                      afterTrack: afterTrack,
                    );
                  }
                  Navigator.pop(context);
                }

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      title: Text('睡眠定时', style: context.type.titleLarge),
                      subtitle: status == null ? null : Text(status),
                      trailing: const CloseButton(),
                    ),
                    const Divider(height: 12),
                    if (status != null)
                      ListTile(
                        leading: const Icon(Icons.timer_off_outlined),
                        title: const Text('取消定时'),
                        onTap: () => set(),
                      ),
                    for (final minutes in [15, 30, 45, 60])
                      ListTile(
                        leading: const Icon(Icons.schedule_rounded),
                        title: Text('$minutes 分钟'),
                        onTap: () => set(minutes: minutes),
                      ),
                    ListTile(
                      leading: const Icon(Icons.music_note_rounded),
                      title: const Text('播完当前歌曲'),
                      trailing: player.sleepAfterTrack
                          ? const Icon(Icons.check_rounded)
                          : null,
                      onTap: () => set(afterTrack: true),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
