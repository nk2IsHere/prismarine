part of 'store.dart';

/// The store on an isolate that reads it. By default the reader holds one
/// published slot at a time. It binds each slot that it receives, calls the
/// listener and holds the slot until [release] or until the next slot
/// arrives. A reader that keeps its slots binds the one it asks for with
/// [bindFrame].
///
/// A reader on the writer's isolate gets each slot within the writer's
/// `publish`, without a port message.
final class FrameReader extends FrameStore {
  /// Attaches to the store of [descriptor], whose writer has the same
  /// [schema].
  factory FrameReader.attach(Schema schema, StoreDescriptor descriptor) {
    if (schema.hash != descriptor.hash) {
      throw ArgumentError(
        'The schema ${schema.name} differs from the schema of the store. '
        'Generate the writer and the reader from the same schema file.',
      );
    }
    return FrameReader._(
      Layout(
        schema,
        descriptor.capacity,
        descriptor.pools,
        chunks: descriptor.chunks,
        archetypes: descriptor.archetypes,
        room: descriptor.room,
      ),
      descriptor.checked,
      descriptor.addresses,
      descriptor.port,
      FrameWriter._onIsolate[descriptor.port],
    );
  }

  FrameReader._(
    Layout layout,
    bool checked,
    List<int> addresses,
    this._writer,
    this._local,
  ) : super._(layout, checked, addresses, Uint32List(0));

  final SendPort _writer;

  /// The writer when it is on this isolate.
  final FrameWriter? _local;
  RawReceivePort? _port;
  bool _listening = false;
  void Function(int frame)? _onFrame;
  int _index = -1;
  int _held = -1;
  int _lastFrame = 0;

  /// False for a slot whose logs keep the order of their writes. Queries by
  /// change then scan the versions.
  bool _sortedLogs = true;

  @override
  bool get _logsReadable => _sortedLogs;

  /// The slots kept unbound in the order they arrived, and their frames.
  bool _keep = false;
  final _kept = Int32List(8);
  final _keptFrames = Int64List(8);
  int _keptCount = 0;

  /// Called once when the writer closes the store, after the reader has
  /// detached.
  void Function()? onClose;

  /// The number of slots that the reader keeps unbound.
  int get kept => _keptCount;

  /// Returns true when the reader keeps the slot of [frame] unbound.
  bool keeps(int frame) {
    for (var i = 0; i < _keptCount; i++) {
      if (_keptFrames[i] == frame) return true;
    }
    return false;
  }

  // alloc-cold: a reader subscribes once
  /// Subscribes to the writer. [onFrame] runs with each slot that the writer
  /// publishes, from the last one published on. Without [keep] the slot is
  /// bound when [onFrame] runs. With [keep] the reader keeps each slot
  /// unbound until [bindFrame] binds it or a later slot, and it gets first
  /// every published slot that the writer has not taken for a frame since,
  /// oldest first.
  void listen(void Function(int frame) onFrame, {bool keep = false}) {
    if (_listening) throw StateError('The reader listens already.');
    _listening = true;
    _onFrame = onFrame;
    _keep = keep;
    if (_local case final w?) {
      w._subscribeLocal(this);
      return;
    }
    final port = _port = RawReceivePort(_onMessage, 'prismarine_ecs reader');
    // alloc: a reader subscribes once
    _writer.send(keep ? (port.sendPort, true) : port.sendPort);
  }

  /// Binds the kept slot of [frame] and releases the slot bound before and
  /// every kept slot of a lower frame. Returns false and changes nothing when
  /// no kept slot holds [frame].
  bool bindFrame(int frame) {
    var i = 0;
    while (i < _keptCount && _keptFrames[i] != frame) {
      i++;
    }
    if (i == _keptCount) return false;
    release();
    for (var k = 0; k < i; k++) {
      _releaseSlot(_kept[k]);
    }
    final s = _kept[i];
    final n = _keptCount - i - 1;
    for (var k = 0; k < n; k++) {
      _kept[k] = _kept[i + 1 + k];
      _keptFrames[k] = _keptFrames[i + 1 + k];
    }
    _keptCount = n;
    _read(s);
    return true;
  }

  /// Releases the slot that the reader holds and unbinds its tables. Kept
  /// slots stay kept.
  void release() {
    final s = _held;
    if (s < 0) return;
    _held = -1;
    _bind(_empty);
    _releaseSlot(s);
  }

  void _releaseSlot(int s) {
    if (_local case final w?) {
      w._releaseSlot(_index, s);
    } else {
      // alloc: a port message, an int that is sent without a Dart object
      _writer.send(_index << 8 | s);
    }
  }

  // alloc-cold: the end of a reader
  /// Closes the worker pools of the reader, releases every slot that it holds
  /// or keeps and detaches from the writer.
  void close() {
    for (var i = _workerPools.length - 1; i >= 0; i--) {
      // The pool frees its memory once its workers have exited.
      unawaited(_workerPools[i].close());
    }
    if (!_listening) return;
    _listening = false;
    final port = _port;
    _port = null;
    _held = -1;
    _keptCount = 0;
    _bind(_empty);
    if (_index >= 0) {
      if (_local case final w?) {
        w._detach(_index);
      } else {
        _writer.send(-(_index + 1));
      }
    }
    port?.close();
    for (var i = 0; i < _tables.length; i++) {
      _tables[i].closeRefs();
    }
  }

  void _onMessage(Object? m) {
    if (m is! int) return;
    if (m < 0) {
      _index = -m - 1;
    } else if (m == _closeCode) {
      close();
      onClose?.call();
    } else if (_keep) {
      _arrive(m);
      _kept[_keptCount] = m;
      _keptFrames[_keptCount++] = _lastFrame;
      _onFrame!(_lastFrame);
    } else {
      release();
      _arrive(m);
      _read(m);
      _onFrame!(frame);
    }
  }

  /// Checks that slot [s] arrives published and in frame order.
  void _arrive(int s) {
    final h = _slots[s].words;
    if (checked &&
        (h[Header.state] != Header.published ||
            h[Header.frame] <= _lastFrame)) {
      _badSlot(s, h[Header.state], h[Header.frame]);
    }
    _lastFrame = h[Header.frame];
  }

  /// Binds slot [s] and reads its header.
  void _read(int s) {
    final v = _slots[s];
    final h = v.words;
    frame = h[Header.frame];
    prevFrame = h[Header.prevFrame];
    highWater = h[Header.highWater];
    live = h[Header.live];
    archetypes = h[Header.archetypes];
    _sortedLogs = h[Header.unsortedLogs] == 0;
    final tracks = v.tracks;
    for (var c = 0; c < tracks.length; c++) {
      tracks[c].length = h[Header.logLengths + c];
    }
    _held = s;
    _bind(s);
  }
}

// alloc-cold: the error of a slot that is not published
Never _badSlot(int slot, int state, int frame) => throw StateError(
  'Slot $slot arrived in state $state with frame $frame. '
  'The writer published it out of order or reused it while it was held.',
);
