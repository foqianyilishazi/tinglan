import 'dart:io';
import '../playback/src/wave_eq.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/l10n.dart';
import '../playback/player.dart';
import '../playback/src/handler.dart' show PlaybackHandler;

Future<void> showAudioQuality(BuildContext context, Player player) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(child: AudioQualityPanel(player: player)),
      ),
    );

class AudioQualityPanel extends StatelessWidget {
  const AudioQualityPanel({super.key, required this.player});

  final Player player;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: player,
    builder: (context, _) {
      final song = player.current;
      final labels = AppStrings.of(context);
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(labels.qualitySource(song?.source)),
            subtitle: Text(
              '${song?.audioDetails ?? labels.qualityUnknown}\n${labels.qualityNote}',
            ),
          ),
          if (player case final ReplayGainPlayer controls)
            SwitchListTile(
              title: const Text('ReplayGain'),
              subtitle: Text(labels.gainTag(song?.replayGain)),
              value: controls.replayGainEnabled,
              onChanged: (value) async {
                try {
                  await controls.setReplayGainEnabled(value);
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.maybeOf(
                      context,
                    )?.showSnackBar(SnackBar(content: Text(labels.gainFailed)));
                  }
                }
              },
            ),
          if (player case final PlaybackHandler audio) ...[
            SwitchListTile(
              title: Text(labels.smoothToggle),
              subtitle: Text(labels.smoothNote),
              value: audio.smooth,
              onChanged: audio.setSmooth,
            ),
            if (audio.createDeck != null && audio.offlineFile != null) ...[
              ListTile(
                title: Text('${labels.crossfade} · ${audio.crossfade} s'),
                subtitle: Text(labels.mixNote),
              ),
              Slider(
                value: audio.crossfade.toDouble(),
                max: 10,
                divisions: 10,
                label: '${audio.crossfade} s',
                semanticFormatterCallback: (v) =>
                    '${labels.crossfade} ${v.round()} s',
                onChanged: (v) => audio.setCrossfade(v.round()),
              ),
            ],
            if (audio.wavePath case final path?)
              _WavePanel(
                key: ValueKey((path, audio.index)),
                audio: audio,
                path: path,
              ),
            if (audio.effectSessions case final sessions?)
              SystemEqualizer(
                sessions: sessions,
                current: () => audio.effectSession,
              ),
          ],
        ],
      );
    },
  );
}

class _WavePanel extends StatefulWidget {
  const _WavePanel({super.key, required this.audio, required this.path});
  final PlaybackHandler audio;
  final String path;
  @override
  State<_WavePanel> createState() => _WavePanelState();
}

class _WavePanelState extends State<_WavePanel> {
  late final check = WaveEq.inspect(File(widget.path));
  late final values = widget.audio.bands.toList();
  @override
  Widget build(BuildContext context) => FutureBuilder<WaveEq?>(
    future: check,
    builder: (context, result) {
      if (!result.hasData) return const SizedBox.shrink();
      final labels = AppStrings.of(context);
      return ExpansionTile(
        title: Text(labels.wavEq),
        children: [
          for (final (i, name) in labels.eqBands.indexed)
            Column(
              children: [
                Text('$name · ${values[i]} dB'),
                Slider(
                  value: values[i].toDouble(),
                  min: -12,
                  max: 6,
                  divisions: 18,
                  semanticFormatterCallback: (v) => '$name ${v.round()} dB',
                  onChanged: (v) => setState(() => values[i] = v.round()),
                ),
              ],
            ),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => setState(() => values.fillRange(0, 3, 0)),
                child: Text(labels.reset),
              ),
              FilledButton(
                onPressed: () =>
                    widget.audio.applyBands(widget.path, values.toList()),
                child: Text(labels.applyEq),
              ),
            ],
          ),
        ],
      );
    },
  );
}

class SystemEqualizer extends StatefulWidget {
  const SystemEqualizer({
    super.key,
    required this.sessions,
    required this.current,
  });
  final Stream<int?> sessions;
  final int? Function() current;
  @override
  State<SystemEqualizer> createState() => _SystemEqualizerState();
}

class _SystemEqualizerState extends State<SystemEqualizer> {
  static const _channel = MethodChannel('app.openm/effects');
  late final _available = _invoke('available');

  Future<bool> _invoke(String method, [int? session]) async {
    try {
      return await _channel.invokeMethod<bool>(method, session) == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _available,
    builder: (context, support) => support.data != true
        ? const SizedBox.shrink()
        : StreamBuilder<int?>(
            stream: widget.sessions,
            initialData: widget.current(),
            builder: (context, snapshot) {
              final id = snapshot.data;
              if (id == null || id <= 0 || snapshot.hasError) {
                return const SizedBox.shrink();
              }
              final labels = AppStrings.of(context);
              return ListTile(
                title: Text(labels.systemEq),
                trailing: const Icon(Icons.open_in_new),
                onTap: () async {
                  if (widget.current() == id && await _invoke('open', id)) {
                    return;
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(content: Text(labels.eqUnavailable)),
                    );
                  }
                },
              );
            },
          ),
  );
}
