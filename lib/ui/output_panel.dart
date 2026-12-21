part of 'now_playing.dart';

Future<void> _outputs(
  BuildContext context,
  Player player,
  Library db,
  Gateway gateway,
  Track song,
) => showModalBottomSheet<void>(
  context: context,
  useSafeArea: true,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _OutputPanel(player, db, gateway, song),
);

class _OutputPanel extends StatefulWidget {
  const _OutputPanel(this.player, this.db, this.gateway, this.song);
  final Player player;
  final Library db;
  final Gateway gateway;
  final Track song;
  @override
  State<_OutputPanel> createState() => _OutputState();
}

class _OutputState extends State<_OutputPanel> {
  OutputSession? session;
  List<DlnaSpeaker>? speakers;
  bool busy = false, failed = false;
  String? device;

  @override
  void dispose() {
    unawaited(session?.stop());
    super.dispose();
  }

  Future<void> scan() async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      speakers = await DlnaSpeaker.discover();
    } catch (_) {
      failed = true;
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> connect(DlnaSpeaker? target) async {
    setState(() {
      busy = true;
      failed = false;
    });
    final selection = session = OutputSession(
      widget.player,
      widget.db,
      widget.gateway,
      widget.song,
      () {
        if (mounted) {
          setState(() {
            session = null;
            device = null;
            busy = false;
          });
        }
      },
    );
    try {
      await selection.start(target);
      if (mounted && !selection.ended) {
        setState(() {
          device = target?.name ?? 'Google Cast';
          busy = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.labels;
    final t = labels._t;
    final available =
        shareableAudio(widget.db, widget.song) != null &&
        identical(widget.player.current, widget.song);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              title: Text(device ?? labels.output),
              subtitle: Text(
                widget.song.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const CloseButton(),
            ),
            if (!available)
              Text(
                t(
                  '请先导入或缓存当前歌曲。',
                  '請先匯入或快取目前歌曲。',
                  'Import or download this track first.',
                  '先にこの曲を取り込むか保存してください。',
                ),
              )
            else ...[
              Text(
                t(
                  '仅投放当前单曲，请选择可信设备。关闭面板将停止分享。',
                  '僅投放目前單曲，請選擇可信裝置。關閉面板將停止分享。',
                  'Choose a trusted device for this track only. Closing this panel stops sharing.',
                  '信頼できる機器を選んでください。この曲のみ共有し、パネルを閉じると終了します。',
                ),
              ),
              if (failed)
                Text(
                  t(
                    '连接失败，请检查设备与网络。',
                    '連線失敗，請檢查裝置與網路。',
                    'Check the device and network, then try again.',
                    '機器とネットワークを確認してください。',
                  ),
                ),
              const SizedBox(height: 16),
              if (busy)
                const LinearProgressIndicator()
              else if (session != null) ...[
                FilledButton(
                  onPressed: () {
                    setState(() => busy = true);
                    unawaited(session!.stop(resume: true));
                  },
                  child: Text(
                    t('回到本机播放', '回到本機播放', 'Play on this device', 'この端末で再生'),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(t('停止投放', '停止投放', 'Stop casting', 'キャストを停止')),
                ),
              ] else ...[
                if (Platform.isAndroid)
                  ListTile(
                    leading: const Icon(Icons.cast),
                    title: const Text('Google Cast'),
                    onTap: () => connect(null),
                  ),
                ListTile(
                  leading: const Icon(Icons.wifi_find),
                  title: Text(
                    t(
                      '查找 DLNA 音箱',
                      '尋找 DLNA 喇叭',
                      'Find DLNA speakers',
                      'DLNA スピーカーを探す',
                    ),
                  ),
                  onTap: scan,
                ),
                if (speakers?.isEmpty == true)
                  Text(
                    t(
                      '未发现设备，请检查是否连接同一局域网。',
                      '未發現裝置，請確認連線至同一區域網路。',
                      'No devices found. Check the local network.',
                      '同じネットワークに機器が見つかりません。',
                    ),
                  ),
                for (final speaker in speakers ?? <DlnaSpeaker>[])
                  ListTile(
                    leading: const Icon(Icons.speaker),
                    title: Text(speaker.name),
                    subtitle: Text(speaker.receiver.address),
                    onTap: () => connect(speaker),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
