import 'package:flutter/material.dart';

import '../core/gateway.dart';
import '../core/library.dart';
import '../core/service.dart';
import '../playback/player.dart';
import 'tracks.dart';

class PrivateLibraryPage extends StatefulWidget {
  const PrivateLibraryPage({
    super.key,
    required this.library,
    required this.gateway,
    required this.service,
    required this.player,
  });
  final Library library;
  final Gateway gateway;
  final ServiceProfile? service;
  final Player player;

  @override
  State<PrivateLibraryPage> createState() => _PrivateLibraryPageState();
}

class _PrivateLibraryPageState extends State<PrivateLibraryPage> {
  String? _name;
  PlayFilter _filter = PlayFilter.frequent;
  int _limit = 100;

  void _choose(String? name, {PlayFilter? filter}) => setState(() {
    _name = name;
    _filter = filter ?? PlayFilter.frequent;
    _limit = 100;
  });

  @override
  void didUpdateWidget(PrivateLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.gateway != oldWidget.gateway ||
        widget.library != oldWidget.library) {
      _name = null;
      _filter = PlayFilter.frequent;
      _limit = 100;
    }
  }

  Future<void> _edit(PrivateCollection view, {String? name}) async {
    final rule = view.rules[name] ?? const SongRule();
    var term = rule.term;
    var state = rule.state;
    var origin = rule.origin;
    var title = name ?? '';
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          scrollable: true,
          title: Text(name == null ? '新建规则歌单' : '编辑规则歌单'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: title,
                readOnly: name != null,
                maxLength: 64,
                decoration: const InputDecoration(labelText: '歌单名称'),
                onChanged: (value) => refresh(() => title = value.trim()),
              ),
              TextFormField(
                initialValue: term,
                maxLength: 120,
                decoration: const InputDecoration(labelText: '歌名、歌手或专辑包含（可选）'),
                onChanged: (value) => term = value.trim(),
              ),
              if (widget.service != null &&
                  widget.service!.kind != ServiceKind.local)
                DropdownButtonFormField<SongOrigin>(
                  isExpanded: true,
                  initialValue: origin,
                  items: [
                    for (final s in SongOrigin.values)
                      DropdownMenuItem(value: s, child: Text(s.label)),
                  ],
                  onChanged: (s) => origin = s!,
                ),
              DropdownButtonFormField<PlayFilter>(
                isExpanded: true,
                initialValue: state,
                items: [
                  for (final s in PlayFilter.values)
                    DropdownMenuItem(value: s, child: Text(s.label)),
                ],
                onChanged: (s) => state = s!,
              ),
            ],
          ),
          actions: [
            if (name != null)
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('删除规则'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed:
                  title.isEmpty ||
                      (name == null && view.rules.containsKey(title))
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || save == null || !view.active) return;
    view.saveRule(
      title,
      save ? SongRule(term: term, origin: origin, state: state) : null,
    );
    _choose(save ? title : null);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('私人音乐库')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: widget.library,
        builder: (context, _) {
          final view = widget.library.collection(
            widget.gateway,
            widget.service,
          );
          if (!view.active) return const Center(child: Text('连接已断开'));
          final stats = view.stats;
          final rules = view.rules;
          final rule = rules[_name] ?? SongRule(state: _filter);
          final results = view.select(rule, limit: _limit + 1);
          final shown = results.take(_limit).toList();
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '近 30 天播放 ${stats.recent} 次',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      Text(
                        '累计 ${stats.plays} 次 · 听过 ${stats.distinct} 首\n仅保存在本机，清除相应播放历史会重置统计。',
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final f in [
                            PlayFilter.frequent,
                            PlayFilter.unplayed,
                          ])
                            ChoiceChip(
                              label: Text(f.label),
                              selected: _name == null && _filter == f,
                              onSelected: (_) => _choose(null, filter: f),
                            ),
                          for (final name in rules.keys)
                            ChoiceChip(
                              label: Text(
                                name,
                                overflow: TextOverflow.ellipsis,
                              ),
                              selected: _name == name,
                              onSelected: (_) => _choose(name),
                            ),
                          ActionChip(
                            avatar: const Icon(Icons.add),
                            label: const Text('新建规则歌单'),
                            onPressed: () => _edit(view),
                          ),
                        ],
                      ),
                      if (_name != null)
                        TextButton.icon(
                          onPressed: () => _edit(view, name: _name),
                          icon: const Icon(Icons.tune),
                          label: Text(
                            [
                              rule.origin.label,
                              rule.state.label,
                              if (rule.term.isNotEmpty) rule.term,
                            ].join(' · '),
                          ),
                        ),
                      if (rule.state == PlayFilter.frequent)
                        const Text('近 30 天内至少播放两次，按播放次数排序。'),
                      if (shown.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 24),
                          child: Text('暂无符合条件的歌曲'),
                        ),
                    ],
                  ),
                ),
              ),
              Songs(shown, widget.player, library: widget.library),
              if (results.length > _limit)
                SliverToBoxAdapter(
                  child: TextButton(
                    onPressed: () => setState(() => _limit += 100),
                    child: const Text('加载更多'),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}
