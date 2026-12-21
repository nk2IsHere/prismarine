part of 'store.dart';

/// The store on the isolate that writes it. [begin] takes a slot that no
/// reader holds and copies into it what changed in the last published one,
/// the writer changes what changed and [publish] sends the slot to each
/// reader.
final class FrameWriter extends FrameStore implements Finalizable {
  /// Makes a store of [schema] for [capacity] entities, with one arena per
  /// slot. A store of one slot cannot begin a frame after its first publish,
  /// which suits a store that no reader reads. [pools] gives the records of
  /// each pool field by its component and field, as `Skin.joints`. [chunks] is the number of chunks, by default
  /// room for the capacity in the archetype of every component, and
  /// [archetypes] the largest number of archetypes. A [checked] store
  /// poisons the slots that no one holds and checks every release.
  ///
  /// A [room] of a capacity and pool sizes reserves address space for them.
  /// Each pool field that it leaves out has no room beyond its size. The
  /// store takes memory only for the pages that it writes, and
  /// [FrameWriter.grown] grows it in place up to the room. A checked store
  /// has no room.
  factory FrameWriter.create(
    Schema schema, {
    required int capacity,
    Map<String, int> pools = const {},
    int slots = 3,
    int chunks = 0,
    int archetypes = 256,
    bool checked = false,
    ({int capacity, Map<String, int> pools})? room,
  }) {
    if (slots < 1 || slots > 8) {
      throw ArgumentError.value(slots, 'slots', 'not in 1 to 8');
    }
    if (checked && room != null) {
      throw ArgumentError.value(room, 'room', 'a checked store has no room');
    }
    final records = _poolSizes(schema, pools, 'pools', null);
    final layout = Layout(
      schema,
      capacity,
      records,
      chunks: chunks,
      archetypes: archetypes,
      room: room == null
          ? null
          : Room(
              room.capacity,
              _poolSizes(schema, room.pools, 'room.pools', records),
            ),
    );
    return _make(layout, slots, checked);
  }

  /// Makes a store laid out for [capacity] entities and [pools] records,
  /// which holds [old]'s entities with their ids, generations, components,
  /// rows and pool ranges in the frame that [old] writes. A pool field that
  /// [pools] leaves out keeps its size. No size may be below [old]'s. [old]
  /// must be in a frame and have no reader and no worker pool. The new store
  /// has published no frame, and [old] stays open until its owner closes it.
  /// The copy takes a few block copies of the bytes in use.
  ///
  /// A store whose sizes fit [old]'s room takes over [old]'s arenas, and
  /// no bytes are copied. [old] then must not be written again. A store
  /// beyond the room gets a copy and a room doubled until it fits.
  factory FrameWriter.grown(
    FrameWriter old, {
    required int capacity,
    Map<String, int> pools = const {},
  }) => _grown(old, capacity, pools);

  FrameWriter._(
    Layout layout,
    bool checked,
    this._raw,
    List<int> addresses, {
    int reserved = 0,
    int side = 0,
  }) : _reserved = reserved,
       _side = side,
       _free = _sideList(layout, side, 0),
       _holds = Int32List(addresses.length),
       _slotFrames = Int64List(addresses.length),
       _pools = [
         for (var p = 0; p < layout.pools.length; p++)
           _PoolRanges(
             layout.pools[p],
             _sideList(layout, side, 1 + p),
             layout,
             layout.schema.pools[p].$1,
             layout.schema.pools[p].$2,
           ),
       ],
       _poolsOf = [
         for (var c = 0; c < layout.slots.components; c++)
           [
             for (var p = 0; p < layout.pools.length; p++)
               if (layout.schema.pools[p].$1 == c) p,
           ],
       ],
       _freeChunks = Uint32List(layout.chunks),
       _addEdge = Int32List(layout.archetypes * layout.slots.components)
         ..fillRange(0, layout.archetypes * layout.slots.components, -1),
       _removeEdge = Int32List(layout.archetypes * layout.slots.components)
         ..fillRange(0, layout.archetypes * layout.slots.components, -1),
       _mask = Uint32List(layout.slots.maskWords),
       _sortCounts = Uint32List(1024),
       _ce = layout.slots.columnsAt,
       _slotShift = Int32List.fromList(layout.slots.shift),
       _slotPer = Int32List.fromList(layout.slots.perRow),
       _versionSlot = Int32List.fromList(layout.slots.versionSlot),
       _slotsEnd = Int32List.fromList(layout.slots.slotsEnd),
       _slotAt = Int32List(layout.slots.length),
       _slotLen = Int32List(layout.slots.length),
       _rowList = Int32List(maxRows),
       super._(
         layout,
         checked,
         addresses,
         Uint32List(layout.size >> chunkShift),
       ) {
    // The writer's isolate ends when its own work ends, readers or not.
    _control = RawReceivePort(_onControl, 'prismarine_ecs writer')
      ..keepIsolateAlive = false;
    _onIsolate[_control.sendPort] = this;
    _own();
  }

  /// Attaches the finalizers that free the arenas when the store is let go
  /// without [close].
  void _own() {
    for (final p in _raw) {
      if (_reserved == 0) {
        _finalizer.attach(
          this,
          p.cast(),
          detach: this,
          externalSize: layout.size,
        );
      } else {
        _roomFinalizer.attach(this, (p.address, _reserved), detach: this);
      }
    }
    if (_side != 0) {
      _roomFinalizer.attach(this, (_side, _sideBytes(layout)), detach: this);
    }
  }

  static final _finalizer = NativeFinalizer(calloc.nativeFree);
  static final _roomFinalizer = Finalizer<(int, int)>(
    (a) => releaseArena(a.$1, a.$2),
  );

  /// The bytes of address space of each arena, or 0 for arenas of `calloc`.
  final int _reserved;

  /// The address of the writer's lists of a store with room, or 0.
  final int _side;

  /// True once a grown store took over the arenas.
  bool _givenAway = false;

  /// The open writers of this isolate by their port, which a reader on the
  /// same isolate finds by its descriptor.
  static final _onIsolate = <SendPort, FrameWriter>{};

  final List<Pointer<Uint8>> _raw;
  late final RawReceivePort _control;

  /// The free ids below [highWater], as a binary min-heap.
  final Uint32List _free;
  int _freeCount = 0;

  final Int32List _holds;

  /// The frame that each slot last held, 0 for none and -1 for a poisoned
  /// slot.
  final Int64List _slotFrames;
  final List<_PoolRanges> _pools;
  final List<List<int>> _poolsOf;

  /// The free chunks below [_chunkTop], as a binary min-heap. The chunks
  /// from [_chunkTop] on were never used.
  final Uint32List _freeChunks;
  int _freeChunkCount = 0;
  int _chunkTop = 1;

  /// The archetype that adds or removes each component from each archetype,
  /// or -1 before the first such move.
  final Int32List _addEdge;
  final Int32List _removeEdge;
  final Uint32List _mask;

  /// The keys of the sort of a change log, made at the first sort. A store
  /// without readers sorts no log.
  // alloc: once per store, at its first publish to a reader
  late final _keys = Uint64List(layout.capacity);
  // alloc: once per store, at its first publish to a reader
  late final _keys2 = Uint64List(layout.capacity);
  final Uint32List _sortCounts;

  /// The word of an archetype's entry that holds the column of slot 0.
  final int _ce;

  /// The column slots of the layout as typed lists. The last three lists
  /// hold the columns and the rows that copying forward collects for one
  /// chunk.
  final Int32List _slotShift;
  final Int32List _slotPer;
  final Int32List _versionSlot;
  final Int32List _slotsEnd;
  final Int32List _slotAt;
  final Int32List _slotLen;
  final Int32List _rowList;

  int _writing = -1;
  int _latest = -1;
  int _latestFrame = 0;

  /// Each reader's port, or the reader itself on this isolate. Null for a
  /// reader that has detached.
  final _readers = <Object?>[];
  final _held = <int>[];
  Completer<bool>? _waiter;
  Timer? _waitTimer;
  Completer<void>? _closing;
  bool _closed = false;

  /// The number of calls of [begin] that found every slot held.
  int slotWaits = 0;

  /// The bytes that the last [begin] copied into its slot.
  int copiedBytes = 0;

  /// The chunks in use.
  int get chunksInUse => _chunkTop - 1 - _freeChunkCount;

  /// Returns the descriptor that [FrameReader.attach] takes on another
  /// isolate.
  StoreDescriptor describe() => StoreDescriptor._(
    schema.hash,
    layout.capacity,
    layout.pools,
    layout.chunks,
    layout.archetypes,
    layout.room,
    [for (var s = 0; s < slots; s++) _slots[s].address],
    checked,
    _control.sendPort,
  );

  /// Starts [frame], which must be above the last published frame. Takes a
  /// slot that no reader holds, copies into it what changed in the last
  /// published slot since the slot's own frame and binds it. Returns false
  /// when readers hold every slot. [waitForSlot] waits for one.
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
    if (_latest >= 0) {
      _copyForward(_latest, s);
    } else {
      copiedBytes = 0;
    }
    _slotFrames[s] = frame;
    final h = v.words;
    h[Header.state] = Header.writing;
    h[Header.frame] = frame;
    h[Header.prevFrame] = _latestFrame;
    final tracks = v.tracks;
    for (var c = 0; c < tracks.length; c++) {
      tracks[c]._reset();
    }
    v.frame = frame;
    this.frame = frame;
    prevFrame = _latestFrame;
    _writing = s;
    _bind(s);
    if (archetypes == 0) _start();
    return true;
  }

  /// Ends the frame, sorts its change logs and sends its slot to each reader.
  /// A frame that no reader receives keeps its logs in the order of their
  /// writes. The tables hold no slot until the next [begin].
  void publish() {
    final s = _writing;
    if (s < 0) _noFrame('publish');
    final v = _slots[s];
    final h = v.words;
    final tracks = v.tracks;
    final sort = _hasReader;
    for (var c = 0; c < tracks.length; c++) {
      if (sort && layout.slots.versionSlot[c] >= 0) _sortLog(c);
      h[Header.logLengths + c] = tracks[c].length;
    }
    h[Header.unsortedLogs] = sort ? 0 : 1;
    h[Header.highWater] = highWater;
    h[Header.live] = live;
    h[Header.archetypes] = archetypes;
    h[Header.state] = Header.published;
    v.frame = -1;
    final old = _latest;
    _latest = s;
    _latestFrame = frame;
    _writing = -1;
    _bind(_empty);
    var local = false;
    for (var r = 0; r < _readers.length; r++) {
      final reader = _readers[r];
      if (reader == null) continue;
      _holds[s]++;
      _held[r] |= 1 << s;
      if (reader is SendPort) {
        // alloc: a port message, an int that is sent without a Dart object
        reader.send(s);
      } else {
        local = true;
      }
    }
    if (old >= 0 && _holds[old] == 0) _freed(old);
    if (!local) return;
    // A reader on this isolate gets the slot last. Its release of the slot
    // it held frees that slot here.
    for (var r = 0; r < _readers.length; r++) {
      if (_readers[r] case final FrameReader reader) reader._onMessage(s);
    }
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

  /// Returns a new id, the lowest one free, without components.
  int spawn() {
    if (_writing < 0) _noFrame('spawn');
    if (_stageChunks != null) _structureInStage('spawn');
    final int id;
    if (_freeCount > 0) {
      id = _free[0];
      _freeCount = _heapPop(_free, _freeCount);
    } else {
      if (highWater == layout.capacity) _full();
      id = highWater++;
    }
    aliveBits[id >> 5] |= 1 << (id & 31);
    _stampByte(layout.alive + 4 * (id >> 5), frame);
    live++;
    _locate(id, 1, _insert(1, id));
    structure++;
    return id;
  }

  /// Takes every component from [id], frees the id and raises its generation.
  void despawn(int id) {
    if (_writing < 0) _noFrame('despawn');
    if (_stageChunks != null) _structureInStage('despawn');
    if (!isAlive(id)) _notAlive(id);
    final l = locations[id];
    final a = l >>> 32;
    for (var c = 0; c < layout.slots.components; c++) {
      if (archetypeHas(a, c)) _lose(c, id, l, a);
    }
    _removeRow(a, (l >>> rowBits) & (maxChunks - 1), l & rowMask);
    locations[id] = 0;
    _stampByte(layout.locations + 8 * id, frame);
    aliveBits[id >> 5] &= ~(1 << (id & 31));
    _stampByte(layout.alive + 4 * (id >> 5), frame);
    generations[id]++;
    _stampByte(layout.generations + 4 * id, frame);
    _freeCount = _heapPush(_free, _freeCount, id);
    live--;
    structure++;
  }

  @override
  void addComponent(int component, int id) {
    if (_writing < 0) _noFrame('add');
    if (_stageChunks != null) _structureInStage('add');
    if (!isAlive(id)) _notAlive(id);
    if (layout.slots.versionSlot[component] < 0) _single(component);
    final l = locations[id];
    final a = l >>> 32;
    if (archetypeHas(a, component)) return;
    final logged = _slots[_writing].lost[component][id] == frame;
    _move(id, l, a, _edge(a, component, true), component);
    if (!logged) _slots[_writing].tracks[component]._add(id);
    structure++;
  }

  @override
  void removeComponent(int component, int id) {
    if (_writing < 0) _noFrame('remove');
    if (_stageChunks != null) _structureInStage('remove');
    if (layout.slots.versionSlot[component] < 0) _single(component);
    final l = locations[id];
    final a = l >>> 32;
    if (!archetypeHas(a, component)) return;
    _lose(component, id, l, a);
    _move(id, l, a, _edge(a, component, false), -1);
    structure++;
  }

  @override
  void resizePool(int pool, int id, int records) {
    if (_writing < 0) _noFrame('resize');
    if (_stageChunks != null) _structureInStage('resizePool');
    if (records < 0) _negative(records);
    final r = _pools[pool];
    final l = locations[id];
    final e = (l >>> 32) * _e;
    final oc = archetypeInfo[e + _ce + r.slot];
    if (oc == 0) _absent(r.component, id);
    final w = _words;
    final oi = (l & 0xFFFFFFFF) + oc;
    final li = (l & 0xFFFFFFFF) + archetypeInfo[e + _ce + r.slot + 1];
    final old = w[li];
    if (records == old) return;
    final bytes = _slots[_writing].bytes;
    final recordBytes = r.stride * r.bytes;
    if (records <= r.reserved[id]) {
      if (records > old) {
        final at = r.data + w[oi] * r.bytes + old * recordBytes;
        final end = at + (records - old) * recordBytes;
        bytes.fillRange(at, end, 0);
        _stampRange(at, end);
      }
    } else {
      final first = r.alloc(records);
      if (first < 0) _poolFull(r, records);
      final to = r.data + first * recordBytes;
      final from = r.data + w[oi] * r.bytes;
      bytes
        ..setRange(to, to + old * recordBytes, bytes, from)
        ..fillRange(to + old * recordBytes, to + records * recordBytes, 0);
      _stampRange(to, to + records * recordBytes);
      if (r.reserved[id] > 0) r.free(w[oi] ~/ r.stride, r.reserved[id]);
      w[oi] = first * r.stride;
      r.reserved[id] = records;
    }
    w[li] = records;
    final vi =
        (l & 0xFFFFFFFF) +
        archetypeInfo[e + _ce + layout.slots.versionSlot[r.component]];
    if (w[vi] != frame) {
      _mark(r.component, vi, (l >>> rowBits) & (maxChunks - 1), id);
    }
  }

  @override
  void _ensureSorted(int component) {
    if (_writing >= 0) _sortLog(component);
  }

  /// Returns true when [resizePool] of [id] in the pool field [pool] to
  /// [records] would find room.
  bool fitsPool(int pool, int id, int records) {
    final r = _pools[pool];
    return records <= r.reserved[id] || r.fits(records);
  }

  /// Returns the end of the highest range in use of the pool field [pool],
  /// in records. A range for [resizePool] is found below it first.
  int poolTop(int pool) => _pools[pool]._top;

  // alloc-cold: the end of a store
  /// Closes the worker pools of the store and frees the slots once every
  /// reader has detached. Throws a [StateError] when a reader is still
  /// attached after [timeout]. The slots then stay allocated. Throws a
  /// [StateError] during a stage.
  Future<void> close({Duration timeout = const Duration(seconds: 5)}) {
    if (_stageChunks != null) _closedInStage();
    return _close(timeout);
  }

  // alloc-cold: the end of a store
  Future<void> _close(Duration timeout) async {
    if (_closed) return;
    while (_workerPools.isNotEmpty) {
      await _workerPools.last.close();
    }
    final c = _closing ??= Completer<void>();
    if (_writing >= 0) _slots[_writing].frame = -1;
    _writing = -1;
    _bind(_empty);
    var attached = false;
    for (final reader in _readers) {
      if (reader is! SendPort) continue;
      reader.send(_closeCode);
      attached = true;
    }
    // A reader on this isolate detaches within the call.
    for (var r = 0; r < _readers.length; r++) {
      if (_readers[r] case final FrameReader reader) {
        reader._onMessage(_closeCode);
      }
    }
    if (!attached && !_closed) _finishClose();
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

  /// Records that [id] at location [l] of archetype [a] loses [component] in
  /// this frame and frees its pool ranges.
  void _lose(int component, int id, int l, int a) {
    final e = a * _e;
    final vi =
        (l & 0xFFFFFFFF) +
        archetypeInfo[e + _ce + layout.slots.versionSlot[component]];
    final logged = _words[vi] == frame;
    final pools = _poolsOf[component];
    for (var i = 0; i < pools.length; i++) {
      final r = _pools[pools[i]];
      if (r.reserved[id] == 0) continue;
      final offset = _words[(l & 0xFFFFFFFF) + archetypeInfo[e + _ce + r.slot]];
      r.free(offset ~/ r.stride, r.reserved[id]);
      r.reserved[id] = 0;
    }
    final v = _slots[_writing];
    v.lost[component][id] = frame;
    _stampByte(layout.lost[component] + 4 * id, frame);
    v.lostBlocks[component][id >> 8] = frame;
    _stampByte(layout.lostBlocks[component] + 4 * (id >> 8), frame);
    if (!logged) v.tracks[component]._add(id);
  }

  int _freeSlot() {
    final n = slots;
    for (var k = 1; k <= n; k++) {
      final s = (_latest + k) % n;
      if (s != _latest && _holds[s] == 0) return s;
    }
    return -1;
  }

  /// Poisons the slot [s] on a checked store and wakes a waiting [begin]. A
  /// poisoned slot gets a whole copy at its next [begin].
  void _freed(int s) {
    if (checked) {
      final longs = _slots[s].i64;
      longs.fillRange(0, longs.length, -1);
      _slotFrames[s] = -1;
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
      _subscribe(m, keep: false);
    } else if (m case (final SendPort port, final bool keep)) {
      _subscribe(port, keep: keep);
    } else if (m is int && m >= 0) {
      _releaseSlot(m >> 8, m & 0xFF);
    } else if (m is int) {
      _detach(-m - 1);
    }
  }

  // alloc-cold: a reader subscribes once
  void _subscribe(SendPort port, {required bool keep}) {
    if (_closed || _closing != null) {
      port.send(_closeCode);
      return;
    }
    final n = _addReader(port, keep: keep);
    port.send(-(_index + 1));
    for (var i = 0; i < n; i++) {
      port.send(_given[i]);
    }
  }

  // alloc-cold: a reader subscribes once
  /// Subscribes [reader] of this isolate, which gets each slot within
  /// [publish].
  void _subscribeLocal(FrameReader reader) {
    if (_closed || _closing != null) {
      reader._onMessage(_closeCode);
      return;
    }
    final n = _addReader(reader, keep: reader._keep);
    reader._index = _index;
    for (var i = 0; i < n; i++) {
      reader._onMessage(_given[i]);
    }
  }

  /// Adds [reader] to the readers as [_index] and holds the slots that it
  /// gets first in [_given]. Returns their number. A reader that keeps its
  /// slots gets every published slot that no frame has taken since, oldest
  /// first, as a frame that it asks for may be older than the latest one.
  /// Another reader gets the latest one.
  int _addReader(Object reader, {required bool keep}) {
    var r = _readers.indexOf(null);
    if (r < 0) {
      r = _readers.length;
      _readers.add(null);
      _held.add(0);
    }
    _readers[r] = reader;
    _held[r] = 0;
    _index = r;
    var n = 0;
    if (keep) {
      for (var s = 0; s < slots; s++) {
        if (s != _writing && _slotFrames[s] > 0) _given[n++] = s;
      }
      // By frame, oldest first.
      for (var i = 1; i < n; i++) {
        final x = _given[i];
        var j = i - 1;
        while (j >= 0 && _slotFrames[_given[j]] > _slotFrames[x]) {
          _given[j + 1] = _given[j];
          j--;
        }
        _given[j + 1] = x;
      }
    } else if (_latest >= 0) {
      _given[n++] = _latest;
    }
    for (var i = 0; i < n; i++) {
      _holds[_given[i]]++;
      _held[r] |= 1 << _given[i];
    }
    return n;
  }

  bool get _hasReader {
    for (var r = 0; r < _readers.length; r++) {
      if (_readers[r] != null) return true;
    }
    return false;
  }

  /// The index of the reader that [_addReader] added and the slots that it
  /// gets first.
  int _index = -1;
  final _given = Int32List(8);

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
    if (_closing == null || _closed) return;
    for (final port in _readers) {
      if (port != null) return;
    }
    _finishClose();
  }

  // alloc-cold: the end of a store
  void _finishClose() {
    _closed = true;
    _onIsolate.remove(_control.sendPort);
    _control.close();
    for (var i = 0; i < _tables.length; i++) {
      _tables[i].closeRefs();
    }
    _finalizer.detach(this);
    _roomFinalizer.detach(this);
    if (!_givenAway) {
      for (final p in _raw) {
        if (_reserved == 0) {
          calloc.free(p);
        } else {
          releaseArena(p.address, _reserved);
        }
      }
      if (_side != 0) releaseArena(_side, _sideBytes(layout));
    }
    _endWait(false);
    _closing?.complete();
  }
}

/// Adds [v] to the binary min-heap of the first [n] words of [heap]. Returns
/// the new count.
int _heapPush(Uint32List heap, int n, int v) {
  var i = n;
  while (i > 0) {
    final parent = (i - 1) >> 1;
    if (heap[parent] <= v) break;
    heap[i] = heap[parent];
    i = parent;
  }
  heap[i] = v;
  return n + 1;
}

/// Takes the top off the binary min-heap of the first [n] words of [heap].
/// Returns the new count.
int _heapPop(Uint32List heap, int n) {
  final count = n - 1;
  final last = heap[count];
  var i = 0;
  while (true) {
    var child = 2 * i + 1;
    if (child >= count) break;
    if (child + 1 < count && heap[child + 1] < heap[child]) child++;
    if (heap[child] >= last) break;
    heap[i] = heap[child];
    i = child;
  }
  if (count > 0) heap[i] = last;
  return count;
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

// alloc-cold: the error of a close during a stage
Never _closedInStage() => throw StateError(
  'The store closed during a stage. Close it after the schedule has run.',
);

// alloc-cold: the error of a full store
Never _full() => throw StateError(
  'The store has no free id. Make it again with a larger capacity.',
);

// alloc-cold: the error of an id that is not live
Never _notAlive(int id) => throw StateError('Entity $id is not live.');

// alloc-cold: the error of an add or a remove of a single component
Never _single(int component) => throw StateError(
  'Component $component is single. It has one record and no entity.',
);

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
