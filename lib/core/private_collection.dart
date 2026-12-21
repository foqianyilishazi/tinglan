part of 'library.dart';

enum PlayFilter {
  all('全部'),
  frequent('最近常听'),
  unplayed('未播放');

  const PlayFilter(this.label);
  final String label;
}

enum SongOrigin {
  all('所有来源'),
  device('本机'),
  account('当前账号');

  const SongOrigin(this.label);
  final String label;
}

class SongRule {
  const SongRule({
    this.term = '',
    this.origin = SongOrigin.all,
    this.state = PlayFilter.all,
  });
  final String term;
  final SongOrigin origin;
  final PlayFilter state;
}

/// A live view, never a merged database. Account history is only used with
/// the authenticated adapter that owns it. A closed login fails shut.
class PrivateCollection {
  PrivateCollection._(this._library, this._gateway, this._service);
  final Library _library;
  final Gateway _gateway;
  final ServiceProfile? _service;

  bool get _offline =>
      _gateway.server == null &&
      _gateway.meting == null &&
      (_service == null || _service.kind == ServiceKind.local);
  OnlineHistory? get _history {
    final history = _gateway.history;
    if (_offline ||
        history == null ||
        !_gateway.configured ||
        _service == null ||
        _gateway.server?.closed == true) {
      return null;
    }
    final account =
        _gateway.server?.accountScope ?? _gateway.meting?.accountScope;
    final expected = account == null
        ? _service.key
        : '${_service.key}:$account';
    return history.scope == expected ? history : null;
  }

  MusicServer? get _server => _history == null ? null : _gateway.server;
  bool get active => _offline || _history != null;
  bool get hasIndex {
    final client = _server;
    return client != null &&
        _library.serverIndex.status(_service!.key, client) != null;
  }

  // Downloads are device-owned offline. During a login do not show caches
  // from another account, or unscoped provider IDs from another gateway.
  Iterable<Track> get deviceSongs {
    final client = _server;
    return _library.tracks.where(
      (s) =>
          s.source == MusicSource.local || _offline || client?.owns(s) == true,
    );
  }

  Iterable<Track> indexed(String query) {
    final client = _server;
    if (client == null) return const [];
    return _library.serverIndex.matching(_service!.key, client, query);
  }

  Map<String, ({int total, int recent, int last})> _counts() {
    final counts = PlayCounts.read(_library._db, PlayCounts.device);
    if (!_offline) counts.removeWhere((key, _) => !key.startsWith('local:'));
    if (_history case final history?) {
      counts.addAll(PlayCounts.read(_library._db, history.scope));
    }
    return counts;
  }

  ({int plays, int recent, int distinct}) get stats {
    final counts = _counts();
    return (
      plays: counts.values.fold<int>(0, (n, c) => n + c.total),
      recent: counts.values.fold<int>(0, (n, c) => n + c.recent),
      distinct: counts.length,
    );
  }

  /// Home never enumerates the catalogue. Resolve at most one batch per mix,
  /// skipping deleted entries and undated legacy plays.
  ({List<Track> frequent, List<Track> rediscover}) homeMixes() {
    final scope = _offline ? PlayCounts.device : _history?.scope;
    if (scope == null) return (frequent: const [], rediscover: const []);
    final counts = PlayCounts.read(_library._db, scope);
    List<Track> mix(bool old) => _ranked(
      counts,
      device: _offline,
      online: !_offline,
      old: old,
      maxCandidates: 48,
    ).take(12).toList(growable: false);
    return (frequent: mix(false), rediscover: mix(true));
  }

  Iterable<Track> _ranked(
    Map<String, ({int total, int recent, int last})> counts, {
    required bool device,
    required bool online,
    bool old = false,
    int? maxCandidates,
  }) sync* {
    final ranked =
        counts.entries
            .where(
              (e) => old
                  ? e.value.recent == 0 && e.value.last > 0 && e.value.total > 0
                  : e.value.recent >= 2,
            )
            .toList()
          ..sort((a, b) {
            final cmp = old
                ? b.value.total.compareTo(a.value.total)
                : b.value.recent.compareTo(a.value.recent);
            return cmp != 0 ? cmp : b.value.last.compareTo(a.value.last);
          });
    final history = _history;
    final client = _server;
    final recent = {
      for (final song in history?.recent ?? const <Track>[])
        if (history!.accepts(song)) song.key: song,
    };
    final prefix = '${client?.source.name}:';
    final keys = ranked
        .take(maxCandidates ?? ranked.length)
        .map((e) => e.key)
        .toList();
    for (var offset = 0; offset < keys.length; offset += 100) {
      final batch = keys.skip(offset).take(100);
      final resolved = <String, Track>{};
      final missing = <String>[];
      for (final key in batch) {
        final copy = _library._byKey[key];
        if (device &&
            copy != null &&
            (_offline ||
                copy.source == MusicSource.local ||
                client?.owns(copy) == true)) {
          resolved[key] = copy;
        } else if (online) {
          if (recent[key] case final song?) {
            resolved[key] = song;
          } else if (client != null && key.startsWith(prefix)) {
            missing.add(key.substring(prefix.length));
          }
        }
      }
      if (missing.isNotEmpty && client != null) {
        resolved.addAll(
          _library.serverIndex.byIds(_service!.key, client, missing),
        );
      }
      yield* batch.map((k) => resolved[k]).whereType<Track>();
    }
  }

  List<Track> select(SongRule rule, {int limit = 100}) {
    if (limit <= 0) return const [];
    final term = rule.term.trim().toLowerCase();
    bool matches(Track song) =>
        term.isEmpty ||
        song.title.toLowerCase().contains(term) ||
        song.album.toLowerCase().contains(term) ||
        song.artist.toLowerCase().contains(term);
    final device = rule.origin != SongOrigin.account;
    final online = rule.origin != SongOrigin.device;
    final counts = rule.state == PlayFilter.all ? null : _counts();
    final songs = <String, Track>{};
    void add(Track song) {
      if (rule.state == PlayFilter.unplayed && counts!.containsKey(song.key)) {
        return;
      }
      if (matches(song)) songs.putIfAbsent(song.key, () => song);
    }

    if (rule.state == PlayFilter.frequent) {
      for (final song in _ranked(counts!, device: device, online: online)) {
        add(song);
        if (songs.length == limit) break;
      }
    } else {
      for (final source in [
        if (device) deviceSongs,
        if (online) indexed(term),
      ]) {
        for (final song in source) {
          add(song);
          if (songs.length == limit) {
            return songs.values.toList(growable: false);
          }
        }
      }
    }
    return songs.values.toList(growable: false);
  }

  String? get _ruleKey => _offline
      ? 'device.rules'
      : _history == null
      ? null
      : 'history.${_history!.scope}.rules';
  Map<String, SongRule> get rules {
    final key = _ruleKey;
    final raw = key == null ? null : _library._setting(key);
    final result = <String, SongRule>{};
    if (raw == null) return result;
    try {
      final rows = jsonDecode(raw);
      if (rows is List) {
        for (final row in rows) {
          if (row case [
            String name,
            String term,
            String origin,
            String state,
          ]) {
            final source = SongOrigin.values.asNameMap()[origin];
            final filter = PlayFilter.values.asNameMap()[state];
            if (source != null && filter != null) {
              result[name] = SongRule(
                term: term,
                origin: source,
                state: filter,
              );
            }
          }
        }
      }
    } on FormatException {
      return {};
    }
    return result;
  }

  void saveRule(String name, SongRule? rule) {
    final key = _ruleKey;
    name = name.trim();
    if (key == null || name.isEmpty) return;
    final updated = rules;
    if (rule == null) {
      updated.remove(name);
    } else {
      updated[name] = rule;
    }
    _library._db.execute('INSERT OR REPLACE INTO settings VALUES(?,?)', [
      key,
      jsonEncode([
        for (final e in updated.entries)
          [e.key, e.value.term.trim(), e.value.origin.name, e.value.state.name],
      ]),
    ]);
  }
}
