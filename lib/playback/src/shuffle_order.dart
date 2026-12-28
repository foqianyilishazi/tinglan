import '../../core/resume.dart';

/// Indices refer to occurrences, not track IDs. Keep at most two rounds for
/// backwards navigation. Lists are immutable so a checkpoint can reuse them.
class ShuffleOrder {
  ShuffleOrder(int count, int current) : _count = count {
    final order = List.generate(count, (i) => i)..shuffle();
    order[order.indexOf(current)] = order.first;
    order.first = current;
    _indices = List.unmodifiable(order);
  }

  ShuffleOrder.restore(this._count, ShuffleSnapshot saved)
    : _cursor = saved.cursor,
      _indices = saved.indices;

  int _count;
  late List<int> _indices;
  int _cursor = 0;

  ShuffleSnapshot get snapshot => (indices: _indices, cursor: _cursor);
  bool get atRoundEnd => (_cursor + 1) % _count == 0;
  int? get upcoming =>
      _cursor + 1 < _indices.length ? _indices[_cursor + 1] : null;

  int move(int step) {
    if (_cursor + step == _indices.length) {
      final next = _roundAfter(_indices.last);
      _indices = List.unmodifiable([
        ..._indices.skip(_indices.length - _count),
        ...next,
      ]);
      _cursor = _count - 1;
    } else if (_cursor + step < 0) {
      _indices = List.unmodifiable([
        ..._roundAfter(_indices.first).reversed,
        ..._indices.take(_count),
      ]);
      _cursor = _count;
    }
    _cursor += step;
    return _indices[_cursor];
  }

  List<int> _roundAfter(int previous) {
    final order = List.generate(_count, (i) => i)..shuffle();
    if (order.first == previous) {
      order.first = order.last;
      order.last = previous;
    }
    return order;
  }

  /// Promote a queue position, not a track ID. Moving an already played item
  /// also moves the cursor so the current song stays selected.
  void moveNext(int slot) {
    final start = _cursor ~/ _count * _count;
    final order = _indices.toList();
    final from = order.indexOf(slot, start);
    if (from < 0 || from == _cursor || from == _cursor + 1) return;
    order.removeAt(from);
    if (from < _cursor) _cursor--;
    order.insert(_cursor + 1, slot);
    // A changed first/last item can now touch the same position in the
    // neighboring round. Only in that case regenerate that round on demand.
    if (order.length > _count && order[_count - 1] == order[_count]) {
      _cursor -= start;
      _indices = List.unmodifiable(order.getRange(start, start + _count));
    } else {
      _indices = List.unmodifiable(order);
    }
  }

  /// After a queue edit preserve visited items and the remainder of this
  /// round. Only a user-requested "play next" overrides the next selection.
  void edit(
    int Function(int) map, {
    List<int> added = const [],
    bool next = false,
  }) {
    final start = _cursor ~/ _count * _count;
    final now = map(_indices[_cursor]);
    final round = [
      for (final i in _indices.getRange(start, start + _count))
        if (map(i) >= 0) map(i),
    ];
    _cursor = round.indexOf(now);
    if (added.isNotEmpty) {
      round.insertAll(next ? _cursor + 1 : round.length, added);
    }
    _count = round.length;
    _indices = List.unmodifiable(round);
  }
}
