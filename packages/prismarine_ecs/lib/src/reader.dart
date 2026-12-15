part of 'store.dart';

/// The store on an isolate that reads it. The reader holds one published slot
/// at a time. It binds each slot that it receives, calls the listener and
/// holds the slot until [release] or until the next slot arrives.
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
      ),
      descriptor.checked,
      descriptor.addresses,
      descriptor.port,
    );
  }

  FrameReader._(Layout layout, bool checked, List<int> addresses, this._writer)
    : super._(layout, checked, addresses, Uint32List(0));

  final SendPort _writer;
  RawReceivePort? _port;
  void Function(int frame)? _onFrame;
  int _index = -1;
  int _held = -1;
  int _lastFrame = 0;

  /// Called once when the writer closes the store, after the reader has
  /// detached.
  void Function()? onClose;

  // alloc-cold: a reader subscribes once
  /// Subscribes to the writer. [onFrame] runs with each slot that the writer
  /// publishes, bound, from the last one published on.
  void listen(void Function(int frame) onFrame) {
    if (_port != null) throw StateError('The reader listens already.');
    _onFrame = onFrame;
    final port = _port = RawReceivePort(_onMessage, 'prismarine_ecs reader');
    _writer.send(port.sendPort);
  }

  /// Releases the slot that the reader holds and unbinds its tables.
  void release() {
    final s = _held;
    if (s < 0) return;
    _held = -1;
    _bind(_empty);
    // alloc: a port message, an int that is sent without a Dart object
    _writer.send(_index << 8 | s);
  }

  // alloc-cold: the end of a reader
  /// Releases the slot that the reader holds and detaches from the writer.
  void close() {
    final port = _port;
    if (port == null) return;
    _port = null;
    _held = -1;
    _bind(_empty);
    if (_index >= 0) _writer.send(-(_index + 1));
    port.close();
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
    } else {
      release();
      _take(m);
    }
  }

  void _take(int s) {
    final v = _slots[s];
    final h = v.words;
    if (checked &&
        (h[Header.state] != Header.published ||
            h[Header.frame] <= _lastFrame)) {
      _badSlot(s, h[Header.state], h[Header.frame]);
    }
    frame = h[Header.frame];
    prevFrame = h[Header.prevFrame];
    highWater = h[Header.highWater];
    live = h[Header.live];
    archetypes = h[Header.archetypes];
    final tracks = v.tracks;
    for (var c = 0; c < tracks.length; c++) {
      tracks[c].length = h[Header.logLengths + c];
    }
    _held = s;
    _lastFrame = frame;
    _bind(s);
    _onFrame!(frame);
  }
}

// alloc-cold: the error of a slot that is not published
Never _badSlot(int slot, int state, int frame) => throw StateError(
  'Slot $slot arrived in state $state with frame $frame. '
  'The writer published it out of order or reused it while it was held.',
);
