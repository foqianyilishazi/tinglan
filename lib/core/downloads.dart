import 'track.dart';

/// Cooperative cancellation handle for an active audio download.
class DownloadToken {
  bool _cancelled = false;
  final _listeners = <void Function()>[];

  bool get cancelled => _cancelled;
  int? byteLimit;

  void checkBytes(int received) {
    final limit = byteLimit;
    if (limit != null && received > limit) throw const CacheBudgetExceeded();
  }

  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callbacks = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final callback in callbacks) {
      callback();
    }
  }
}

class CacheBudgetExceeded extends MusicError {
  const CacheBudgetExceeded() : super('缓存预算不足，请清理缓存或提高预算');
}

/// Snapshot of an in-flight or failed track download managed by [Library].
class DownloadTask {
  const DownloadTask({
    required this.track,
    this.received = 0,
    this.total,
    this.error,
  });

  final Track track;
  final int received;
  final int? total;
  final String? error;

  bool get failed => error != null;

  double? get progress {
    final size = total;
    if (size == null || size <= 0) return null;
    return (received / size).clamp(0.0, 1.0);
  }

  DownloadTask copyWith({int? received, int? total, String? error}) =>
      DownloadTask(
        track: track,
        received: received ?? this.received,
        total: total ?? this.total,
        error: error,
      );
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const kb = 1024;
  const mb = kb * 1024;
  const gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(1)} KB';
  return '$bytes B';
}
