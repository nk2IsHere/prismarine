part of 'store.dart';

/// The store on the isolate that writes it. [begin] takes a slot that no
/// reader holds as a copy of the last published one, the writer changes what
/// changed and [publish] sends the slot to each reader.
final class FrameWriter extends FrameStore implements Finalizable {
  /// Makes a store of [schema] for [capacity] entities, with one arena per
  /// slot. [pools] gives the records of each pool field by its component and
  /// field, as `Skin.joints`. A [checked] store poisons the slots that no one
  /// holds and checks every release.
  factory FrameWriter.create(
    Schema schema, {
    required int capacity,
    Map<String, int> pools = const {},
    int slots = 3,
    bool checked = false,
  }) {
    if (slots < 2 || slots > 8) {
      throw ArgumentError.value(slots, 'slots', 'not in 2 to 8');
    }
    final records = <int>[];
    final keys = <String>{};
    for (final (c, f) in schema.pools) {
      final component = schema.components[c];
      final key = '${component.name}.${component.fields[f].name}';
      final n = pools[key];
      if (n == null) {
        throw ArgumentError('The pool field $key has no size in pools.');
      }
      records.add(n);
      keys.add(key);
    }
    for (final key in pools.keys) {
      if (!keys.contains(key)) {
        throw ArgumentError(
          '$key in pools is not a pool field of the schema ${schema.name}.',
        );
      }
    }
    final layout = Layout(schema, capacity, records);
    final raw = [
      for (var s = 0; s < slots; s++) calloc<Uint8>(layout.size + 63),
    ];
    return FrameWriter._(layout, checked, raw, [
      for (final p in raw) (p.address + 63) & ~63,
    ]);
  }

  FrameWriter._(super.layout, super.checked, this._raw, super.addresses)
    : _free = Uint32List(layout.capacity),
      _holds = Int32List(addresses.length),
      _pools = [
        for (final (c, f) in layout.schema.pools)
          _PoolRanges(
            layout.pools[layout.components[c].pools[f]],
            layout.capacity,
            layout,
            c,
            f,
          ),
      ],
      super._() {
    // The writer's isolate ends when its own work ends, readers or not.
    _control = RawReceivePort(_onControl, 'prismarine_ecs writer')
      ..keepIsolateAlive = false;
    for (final p in _raw) {
      _finalizer.attach(
        this,
        p.cast(),
        detach: this,
        externalSize: layout.size,
      );
    }
  }

  static final _finalizer = NativeFinalizer(calloc.nativeFree);

  final List<Pointer<Uint8>> _raw;
  late final RawReceivePort _control;

  /// The free ids below [highWater], as a binary min-heap.
  final Uint32List _free;
  int _freeCount = 0;

  final Int32List _holds;
  final List<_PoolRanges> _pools;
  int _writing = -1;
  int _latest = -1;
  int _latestFrame = 0;
  final _readers = <SendPort?>[];
  final _held = <int>[];
  Completer<bool>? _waiter;
  Timer? _waitTimer;
  Completer<void>? _closing;
  bool _closed = false;

  /// The number of calls of [begin] that found every slot held.
  int slotWaits = 0;

  /// Returns the descriptor that [FrameReader.attach] takes on another
  /// isolate.
  StoreDescriptor describe() => StoreDescriptor._(
    schema.hash,
    layout.capacity,
    layout.pools,
    [for (var s = 0; s < slots; s++) _slots[s].address],
    checked,
    _control.sendPort,
  );

  /// Starts [frame], which must be above the last published frame. Takes a
  /// slot that no reader holds, copies the last published slot into it and
  /// binds it. Returns false when readers hold every slot. [waitForSlot]
  /// waits for one.
  bool begin(int frame) {
    if (_closed) _closedError();
    if (_writing >= 0) _beganTwice(frame);
    if (frame <= _latestFrame || frame > 0xFFFFFFFE) _badFrame(frame);
    final s = _freeSlot();
    if (s < 0) {
      slotWaits++;
      return false;
    }
    final v = _slots[s];
    if (_latest >= 0) v.longs.setAll(0, _slots[_latest].longs);
    final h = v.words;
    h[Header.state] = Header.writing;
    h[Header.frame] = frame;
    h[Header.prevFrame] = _latestFrame;
    final tracks = v.tracks;
    for (var c = 0; c < tracks.length; c++) {
      tracks[c]._reset(frame);
    }
    this.frame = frame;
    prevFrame = _latestFrame;
    _writing = s;
    _bind(s);
    return true;
  }

  /// Ends the frame, sorts its change logs and sends its slot to each reader.
  /// The tables hold no slot until the next [begin].
  void publish() {
    final s = _writing;
    if (s < 0) _noFrame('publish');
    final v = _slots[s];
    final h = v.words;
    final tracks = v.tracks;
    for (var c = 0; c < tracks.length; c++) {
      tracks[c].sort(highWater);
      h[Header.logLengths + c] = tracks[c].length;
    }
    h[Header.highWater] = highWater;
    h[Header.live] = live;
    h[Header.state] = Header.published;
    final old = _latest;
    _latest = s;
    _latestFrame = frame;
    _writing = -1;
    _bind(_empty);
    for (var r = 0; r < _readers.length; r++) {
      final port = _readers[r];
      if (port == null) continue;
      _holds[s]++;
      _held[r] |= 1 << s;
      // alloc: a port message, an int that is sent without a Dart object
      port.send(s);
    }
    if (old >= 0 && _holds[old] == 0) _freed(old);
  }

  // alloc-cold: a wait while readers hold every slot
  /// Completes with true once a slot is free for [begin], or with false after
  /// [timeout].
  Future<bool> waitForSlot(Duration timeout) {
    if (_freeSlot() >= 0) return Future.value(true);
    final w = _waiter ??= Completer<bool>();
    _waitTimer ??= Timer(timeout, () => _endWait(false));
    return w.future;
  }

  // alloc-cold: a report
  /// Returns the slots that each reader holds, as text for a report.
  String describeHolds() => [
    for (var r = 0; r < _readers.length; r++)
      if (_readers[r] != null)
        'reader $r: ${[for (var s = 0; s < slots; s++)
          if (_held[r] & (1 << s) != 0) s].join(' ')}',
  ].join(', ');

  /// Returns a new id, the lowest one free.
  int spawn() {
    if (_writing < 0) _noFrame('spawn');
    final int id;
    if (_freeCount > 0) {
      id = _popFree();
    } else {
      if (highWater == layout.capacity) _full();
      id = highWater++;
    }
    aliveBits[id >> 5] |= 1 << (id & 31);
    live++;
    return id;
  }

  /// Takes every component from [id], frees the id and raises its generation.
  void despawn(int id) {
    if (_writing < 0) _noFrame('despawn');
    if (!isAlive(id)) _notAlive(id);
    for (var c = 0; c < layout.components.length; c++) {
      removeComponent(c, id);
    }
    aliveBits[id >> 5] &= ~(1 << (id & 31));
    generations[id]++;
    _pushFree(id);
    live--;
  }

  @override
  void addComponent(int component, int id) {
    if (_writing < 0) _noFrame('add');
    if (!isAlive(id)) _notAlive(id);
    final v = _slots[_writing];
    final t = v.tracks[component];
    final w = id >> 5, m = 1 << (id & 31);
    if (t.presence[w] & m != 0) return;
    t.presence[w] |= m;
    final p = layout.components[component];
    final fields = schema.components[component].fields;
    for (var f = 0; f < fields.length; f++) {
      final field = fields[f];
      if (field.pool) continue;
      if (field.type == FieldType.bit) {
        v.words[(p.columns[f] >> 2) + w] &= ~m;
      } else {
        final n = field.count * field.type.bytes;
        final at = p.columns[f] + id * n;
        v.bytes.fillRange(at, at + n, 0);
      }
    }
    if (t.versions[id] != t.frame) t.mark(id);
  }

  @override
  void removeComponent(int component, int id) {
    if (_writing < 0) _noFrame('remove');
    final v = _slots[_writing];
    final t = v.tracks[component];
    final w = id >> 5, m = 1 << (id & 31);
    if (t.presence[w] & m == 0) return;
    t.presence[w] &= ~m;
    final pools = layout.components[component].pools;
    for (var f = 0; f < pools.length; f++) {
      if (pools[f] >= 0) _release(_pools[pools[f]], v, id);
    }
    if (t.versions[id] != t.frame) t.mark(id);
  }

  @override
  void resizePool(int pool, int id, int records) {
    if (_writing < 0) _noFrame('resize');
    if (records < 0) _negative(records);
    final r = _pools[pool];
    final v = _slots[_writing];
    final t = v.tracks[r.component];
    if ((t.presence[id >> 5] >> (id & 31)) & 1 == 0) _absent(r.component, id);
    final words = v.words;
    final old = words[r.lengths + id];
    if (records == old) return;
    final recordBytes = r.stride * r.bytes;
    if (records <= r.reserved[id]) {
      if (records > old) {
        final at = r.data + words[r.offsets + id] * r.bytes + old * recordBytes;
        v.bytes.fillRange(at, at + (records - old) * recordBytes, 0);
      }
    } else {
      final first = r.alloc(records);
      if (first < 0) _poolFull(r, records);
      final to = r.data + first * recordBytes;
      final from = r.data + words[r.offsets + id] * r.bytes;
      v.bytes
        ..setRange(to, to + old * recordBytes, v.bytes, from)
        ..fillRange(to + old * recordBytes, to + records * recordBytes, 0);
      if (r.reserved[id] > 0) {
        r.free(words[r.offsets + id] ~/ r.stride, r.reserved[id]);
      }
      words[r.offsets + id] = first * r.stride;
      r.reserved[id] = records;
    }
    words[r.lengths + id] = records;
    if (t.versions[id] != t.frame) t.mark(id);
  }

  /// Returns true when [resizePool] of [id] in the pool field [pool] to
  /// [records] would find room.
  bool fitsPool(int pool, int id, int records) {
    final r = _pools[pool];
    return records <= r.reserved[id] || r.fits(records);
  }

  // alloc-cold: the end of a store
  /// Frees the slots once every reader has detached. Throws a [StateError]
  /// when a reader is still attached after [timeout]. The slots then stay
  /// allocated.
  Future<void> close({Duration timeout = const Duration(seconds: 5)}) async {
    if (_closed) return;
    final c = _closing ??= Completer<void>();
    _writing = -1;
    _bind(_empty);
    var attached = false;
    for (final port in _readers) {
      if (port == null) continue;
      port.send(_closeCode);
      attached = true;
    }
    if (!attached) _finishClose();
    final done = await c.future
        .then((_) => true)
        .timeout(timeout, onTimeout: () => false);
    if (!done) {
      throw StateError(
        'Readers still hold the store after $timeout (${describeHolds()}). '
        'Its slots stay allocated.',
      );
    }
  }

  void _release(_PoolRanges r, _Slot v, int id) {
    final words = v.words;
    if (r.reserved[id] > 0) {
      r.free(words[r.offsets + id] ~/ r.stride, r.reserved[id]);
      r.reserved[id] = 0;
    }
    words[r.offsets + id] = 0;
    words[r.lengths + id] = 0;
  }

  int _freeSlot() {
    final n = slots;
    for (var k = 1; k <= n; k++) {
      final s = (_latest + k) % n;
      if (s != _latest && _holds[s] == 0) return s;
    }
    return -1;
  }

  /// Poisons the slot [s] on a checked store and wakes a waiting [begin].
  void _freed(int s) {
    if (checked) {
      final longs = _slots[s].longs;
      longs.fillRange(0, longs.length, -1);
    }
    if (_waiter != null) _endWait(true);
  }

  // alloc-cold: the end of a wait while readers held every slot
  void _endWait(bool ok) {
    _waitTimer?.cancel();
    _waitTimer = null;
    final w = _waiter;
    _waiter = null;
    w?.complete(ok);
  }

  void _onControl(Object? m) {
    if (m is SendPort) {
      _subscribe(m);
    } else if (m is int && m >= 0) {
      _releaseSlot(m >> 8, m & 0xFF);
    } else if (m is int) {
      _detach(-m - 1);
    }
  }

  // alloc-cold: a reader subscribes once
  void _subscribe(SendPort port) {
    if (_closed || _closing != null) {
      port.send(_closeCode);
      return;
    }
    var r = _readers.indexOf(null);
    if (r < 0) {
      r = _readers.length;
      _readers.add(null);
      _held.add(0);
    }
    _readers[r] = port;
    _held[r] = 0;
    port.send(-(r + 1));
    if (_latest >= 0) {
      _holds[_latest]++;
      _held[r] |= 1 << _latest;
      port.send(_latest);
    }
  }

  void _releaseSlot(int r, int s) {
    if (r >= _held.length || s >= slots || _held[r] & (1 << s) == 0) {
      if (checked) _badRelease(r, s);
      return;
    }
    _held[r] &= ~(1 << s);
    if (--_holds[s] == 0 && s != _latest) _freed(s);
  }

  // alloc-cold: a reader detaches once
  void _detach(int r) {
    if (r >= _readers.length || _readers[r] == null) return;
    for (var s = 0; s < slots; s++) {
      if (_held[r] & (1 << s) != 0) _releaseSlot(r, s);
    }
    _readers[r] = null;
    if (_closing == null) return;
    for (final port in _readers) {
      if (port != null) return;
    }
    _finishClose();
  }

  // alloc-cold: the end of a store
  void _finishClose() {
    _closed = true;
    _control.close();
    for (var i = 0; i < _tables.length; i++) {
      _tables[i].closeRefs();
    }
    _finalizer.detach(this);
    for (final p in _raw) {
      calloc.free(p);
    }
    _endWait(false);
    _closing?.complete();
  }

  void _pushFree(int id) {
    var i = _freeCount++;
    while (i > 0) {
      final parent = (i - 1) >> 1;
      if (_free[parent] <= id) break;
      _free[i] = _free[parent];
      i = parent;
    }
    _free[i] = id;
  }

  int _popFree() {
    final top = _free[0];
    final last = _free[--_freeCount];
    var i = 0;
    while (true) {
      var child = 2 * i + 1;
      if (child >= _freeCount) break;
      if (child + 1 < _freeCount && _free[child + 1] < _free[child]) child++;
      if (_free[child] >= last) break;
      _free[i] = _free[child];
      i = child;
    }
    if (_freeCount > 0) _free[i] = last;
    return top;
  }
}

// alloc-cold: the error of a frame begun twice
Never _beganTwice(int frame) => throw StateError(
  'Frame $frame began while the last frame was not published. '
  'Call publish first.',
);

// alloc-cold: the error of a frame out of order
Never _badFrame(int frame) => throw StateError(
  'Frame $frame is not above the last published frame or not below 2^32 - 1.',
);

// alloc-cold: the error of a write outside a frame
Never _noFrame(String what) => throw StateError(
  'The writer called $what outside a frame. Call begin first.',
);

// alloc-cold: the error of a closed store
Never _closedError() => throw StateError('The store is closed.');

// alloc-cold: the error of a full store
Never _full() => throw StateError(
  'The store has no free id. Make it again with a larger capacity.',
);

// alloc-cold: the error of an id that is not live
Never _notAlive(int id) => throw StateError('Entity $id is not live.');

// alloc-cold: the error of a pool write without the component
Never _absent(int component, int id) =>
    throw StateError('Entity $id does not have component $component.');

// alloc-cold: the error of a negative record count
Never _negative(int records) =>
    throw ArgumentError.value(records, 'records', 'negative');

// alloc-cold: the error of a full pool
Never _poolFull(_PoolRanges r, int records) => throw StateError(
  'A pool of component ${r.component} has no range of $records records. '
  'Make the store again with a larger pool.',
);

// alloc-cold: the error of a release by a reader that does not hold the slot
Never _badRelease(int reader, int slot) => throw StateError(
  'Reader $reader released slot $slot, which it does not hold.',
);
