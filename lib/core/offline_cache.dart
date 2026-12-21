import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'downloads.dart';
import 'gateway.dart';
import 'library.dart';
import 'track.dart';

/// One queue per library, shared by playlist, album, retry and song actions.
class OfflineCache extends ChangeNotifier {
  OfflineCache._(this.library);
  static final _queues = Expando<OfflineCache>();
  static OfflineCache of(Library library) =>
      _queues[library] ??= OfflineCache._(library);

  final Library library;
  static const _key = 'audioBudgetBytes';
  static const defaultBudget = 2 * 1024 * 1024 * 1024;
  int get budget {
    final value = int.tryParse(library.readPreference(_key) ?? '');
    return value != null && value > 0 ? value : defaultBudget;
  }

  void setBudget(int bytes) {
    if (bytes <= 0) throw ArgumentError.value(bytes);
    if (running || library.activeDownloadCount != 0) {
      throw const MusicError('请在下载结束后调整预算');
    }
    library.writePreference(_key, '$bytes');
    notifyListeners();
  }

  late Future<void> _tail = Future.value();
  DownloadToken? _current;
  bool _cancel = false;
  bool _running = false;
  bool get running => _running;
  String? _status;
  String? get status => _status;

  void cancel() {
    if (!_running || _cancel) return;
    _cancel = true;
    _current?.cancel();
    _status = '正在取消批量缓存…';
    notifyListeners();
  }

  bool _eligible(Gateway gateway, Track song) =>
      song.source != MusicSource.local &&
      gateway.canAccess(song) &&
      !library.downloading(song) &&
      library.cachedPath(song) == null;

  List<Track> candidates(Gateway gateway, Iterable<Track> songs) {
    final seen = <String>{};
    return [
      for (final song in songs)
        if (seen.add(song.key) && _eligible(gateway, song)) song,
    ];
  }

  Future<void> download(Gateway gateway, Track song) =>
      _start(gateway, song, batch: false);

  Future<void> _start(Gateway gateway, Track song, {required bool batch}) {
    if (!gateway.canAccess(song)) throw const MusicError('请先连接这首歌所属的音乐服务');
    // Include DB registration in the serialized section: a simultaneous retry
    // must not claim the same remaining bytes as a batch transfer.
    final previous = _tail;
    final joined = library.downloading(song);
    final result = library.startDownload(song, (path, report, token) async {
      if (batch) {
        _current = token;
        if (_cancel) token.cancel();
      }
      final cancelled = Completer<void>();
      token.onCancel(cancelled.complete);
      await Future.any([previous, cancelled.future]);
      if (token.cancelled) throw const MusicError('下载已取消');
      if (!gateway.canAccess(song)) throw const MusicError('音乐服务已断开');
      final room = budget - library.cacheBytes;
      if (room <= 0) throw const CacheBudgetExceeded();
      token.byteLimit = room;
      final file = File(path);
      final existed = file.existsSync();
      try {
        await gateway.download(
          song,
          path,
          token: token,
          onProgress: (received, total) {
            token.checkBytes(received);
            report(received, total);
          },
        );
        if (token.cancelled) throw const MusicError('下载已取消');
        if (!gateway.canAccess(song)) throw const MusicError('音乐服务已断开');
        final bytes = file.lengthSync();
        if (bytes <= 0) throw const MusicError('下载未完成，请重试');
        token.checkBytes(bytes);
      } catch (_) {
        // Gateway normally stages atomically. Also protect against a late
        // disconnect or an adapter that omits progress or writes partial data.
        if (!existed && file.existsSync()) file.deleteSync();
        rethrow;
      }
    });
    if (!joined) {
      _tail = Future.wait([
        previous,
        result,
      ]).then<void>((_) {}, onError: (Object _) {});
    }
    return result;
  }

  Future<String> run(Gateway gateway, Iterable<Track> songs) async {
    if (running) throw const MusicError('已有批量缓存任务，请在下载管理中查看');
    final queue = candidates(gateway, songs);
    if (queue.isEmpty) return '没有可下载的歌曲';
    _running = true;
    _cancel = false;
    var done = 0, failed = 0, consecutive = 0;
    var reason = '批量缓存完成';
    try {
      for (final song in queue) {
        if (_cancel) break;
        if (!gateway.canAccess(song)) {
          reason = '音乐服务已断开';
          break;
        }
        if (!_eligible(gateway, song)) continue;
        if (library.cacheBytes >= budget) {
          reason = '缓存预算已用完';
          break;
        }
        _status =
            '批量缓存 ${done + failed + 1}/${queue.length} · 已缓存 $done 首，失败 $failed 首';
        notifyListeners();
        if (_cancel) break;
        try {
          await _start(gateway, song, batch: true);
          done++;
          consecutive = 0;
        } catch (error) {
          if (_current?.cancelled == true || _cancel) {
            _cancel = true;
            break;
          }
          if (!gateway.canAccess(song)) {
            reason = '音乐服务已断开';
            break;
          }
          failed++;
          if (error is CacheBudgetExceeded) {
            reason = '缓存预算不足';
            break;
          }
          if (++consecutive >= 3) {
            reason = '连续失败 3 首，已停止';
            break;
          }
        } finally {
          _current = null;
        }
      }
    } catch (_) {
      reason = '批量缓存中断';
    } finally {
      _running = false;
      if (_cancel) reason = '已取消批量缓存';
      _status =
          '$reason · 已缓存 $done 首，失败 $failed 首，未下载 ${queue.length - done - failed} 首';
      notifyListeners();
    }
    return _status!;
  }
}
