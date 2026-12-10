part of 'plan_codec.dart';

/// Returns the hash of the bytes of [b], FNV-1a over 64-bit words and then
/// the tail bytes. The hash and length of a block reveal its change in
/// place. Each step is a bijection of the hash and one changed word always
/// changes it. Several changes cancel only by a 64-bit collision.
int _hash(Uint8List b) {
  var h = 0xcbf29ce484222325;
  final n = b.length;
  var i = 0;
  if (b.offsetInBytes % 8 == 0) {
    // Each little-endian word from its bytes, the bits that an Int64 view
    // reads, without a buffer object and a view per hash.
    final words = n ~/ 8;
    for (var k = 0; k < words; k++) {
      final o = k * 8;
      final lo = b[o] | b[o + 1] << 8 | b[o + 2] << 16 | b[o + 3] << 24;
      final hi = b[o + 4] | b[o + 5] << 8 | b[o + 6] << 16 | b[o + 7] << 24;
      h = (h ^ (lo | hi << 32)) * 0x100000001b3;
    }
    i = words * 8;
  }
  for (; i < n; i++) {
    h = (h ^ b[i]) * 0x100000001b3;
  }
  return h;
}

/// Whether [a] holds the ids of [b] in the same order.
bool _sameIds(List<int> a, List<int>? b) {
  if (identical(a, b)) return true;
  if (b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The row of a pass as last sent, with its draw and the sending of the pass
/// that held it.
final class _SentRow {
  _SentRow(this.plan, this.stamp);
  DrawPlan plan;
  int stamp;
}

/// The rows of a pass as sent, by row id, with the id and plan lists sent
/// last and the count of the sendings that changed them.
final class _SentRows {
  final rows = <int, _SentRow>{};
  List<int>? ids;
  List<DrawPlan>? plans;
  int stamp = 0;
}

/// A kept pass changed in place on the reader. An edit changes a few draws,
/// a reshape all draws and a rows reshape the draws and the rows.
extension _PassEdits on PlanWriter {
  /// Writes the edit of the kept pass at [at] from [last] to [r] when only
  /// a few of its draws changed. The pass of the reader holds the draws of
  /// [last]. Returns true when it wrote the edit.
  bool _passEdit(int at, RenderPassPlan last, RenderPassPlan r) {
    final id = _passIds[at];
    if (id < 0 || !identical(_objects[id], _keptPass[at])) return false;
    if (!_sameShape(last, r)) return false;
    final a = last.draws, b = r.draws;
    var n = 0;
    for (var i = 0; i < b.length; i++) {
      if (!identical(a[i], b[i])) n++;
    }
    if (n == 0 || n * 4 > b.length) return false;
    _int(tagRenderEdit);
    _int(id);
    _int(n);
    for (var i = 0; i < b.length; i++) {
      if (identical(a[i], b[i])) continue;
      _int(i);
      _draw(b[i]);
    }
    _lastUse[id] = _message;
    for (var i = 0; i < b.length; i++) {
      if (_ids[b[i]] case final k?) _lastUse[k] = _message;
    }
    return true;
  }

  /// Writes [r] as a reshape of the kept pass at [at], with every draw again
  /// and most of them by id. The pass of the reader holds the attachments of
  /// [last]. Returns true when it wrote the reshape.
  bool _passReshape(int at, RenderPassPlan last, RenderPassPlan r) {
    final id = _passIds[at];
    if (id < 0 || !identical(_objects[id], _keptPass[at])) return false;
    if (!_sameAttachments(last, r)) return false;
    final b = r.draws;
    _int(tagRenderReshape);
    _int(id);
    _int(b.length);
    for (var i = 0; i < b.length; i++) {
      _draw(b[i]);
    }
    _lastUse[id] = _message;
    for (var i = 0; i < b.length; i++) {
      if (_ids[b[i]] case final k?) _lastUse[k] = _message;
    }
    return true;
  }

  /// Writes [r], a pass with rows, into the kept pass at [at]. It writes every
  /// draw again, most of them by id. The changes of the rows follow. The pass
  /// of the reader holds the attachments of [last]. Returns true when it wrote
  /// the pass.
  bool _passRows(int at, RenderPassPlan last, RenderPassPlan r) {
    final id = _passIds[at];
    if (id < 0 || !identical(_objects[id], _keptPass[at])) return false;
    if (!_sameAttachments(last, r)) return false;
    final b = r.draws;
    _int(tagRenderRows);
    _int(id);
    _int(b.length);
    for (var i = 0; i < b.length; i++) {
      _draw(b[i]);
    }
    _rows(r);
    _lastUse[id] = _message;
    for (var i = 0; i < b.length; i++) {
      if (_ids[b[i]] case final k?) _lastUse[k] = _message;
    }
    return true;
  }
}

/// The rows of a pass as the writer sends them.
extension _WriterRows on PlanWriter {
  /// Writes the rows of [r] as a change to the rows of the reader. It writes
  /// the rows whose draw is not the one sent under their id, the ids gone
  /// since and, when the id list changed, the ids in their order: a pass
  /// that keeps the order of its draws draws its rows in that order. The
  /// first time the rows of a pass are sent, the reader starts its table
  /// afresh. The id and plan lists sent last, sent again (keptRowSet),
  /// change nothing.
  void _rows(RenderPassPlan r) {
    final rows = r.rows;
    if (rows == null) {
      _int(0);
      return;
    }
    final fresh = !_sentRows.containsKey(r.name);
    final sent = _sentRows[r.name] ??= _SentRows();
    _int(fresh ? 2 : 1);
    final changed = _changedRows..clear();
    final reordered = !_sameIds(rows.ids, sent.ids);
    if (reordered || !identical(rows.plans, sent.plans)) {
      sent
        ..ids = rows.ids
        ..plans = rows.plans;
      final stamp = ++sent.stamp;
      final byId = sent.rows;
      for (var i = 0; i < rows.ids.length; i++) {
        final id = rows.ids[i], plan = rows.plans[i];
        final had = byId[id];
        if (had == null) {
          changed.add(i);
          byId[id] = _SentRow(plan, stamp);
          continue;
        }
        // The changed rows are found in place without a record per row.
        if (!identical(had.plan, plan)) changed.add(i);
        had
          ..plan = plan
          ..stamp = stamp;
      }
    }
    _int(changed.length);
    for (var k = 0; k < changed.length; k++) {
      final i = changed[k];
      _int(rows.ids[i]);
      _draw(rows.plans[i]);
    }
    final gone = _goneRows..clear();
    _goneStamp = sent.stamp;
    sent.rows.forEach(_goneOne_);
    _int(gone.length);
    for (var k = 0; k < gone.length; k++) {
      sent.rows.remove(gone[k]);
      _int(gone[k]);
    }
    _int(reordered ? rows.ids.length : -1);
    if (reordered) {
      for (var i = 0; i < rows.ids.length; i++) {
        _int(rows.ids[i]);
      }
    }
    // The bounds of a changed row go with it. The culling values go with
    // every message.
    final bounds = rows.bounds;
    _int(bounds == null ? 0 : 1);
    if (bounds != null) {
      for (var k = 0; k < changed.length; k++) {
        final i = changed[k];
        for (var j = 0; j < 10; j++) {
          _double(bounds[i * 10 + j]);
        }
      }
    }
    final params = rows.params;
    _int(params?.length ?? -1);
    if (params != null) {
      for (var i = 0; i < params.length; i++) {
        _double(params[i]);
      }
    }
  }
}
