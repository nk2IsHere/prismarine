// prismarine G21: kept draws (third_party/flutter_engine patch 0043).
part of flutter_gpu;

// Whether the engine keeps draws of every kind with frame tables.
final bool _prismarineEngineKeptDraws = DynamicLibrary.process().providesSymbol(
  'InternalFlutterGpu_RenderPass_PrismarineReplayRange',
);

/// prismarine G21: whether passes share a frame table by version
/// ([PrismarineRenderPassKept.setFrameTableVersion]) on the running engine.
bool get prismarineFrameTableVersionsSupported =>
    _prismarineEngineTableVersions;

// Whether passes share a frame table by version (patch 0051).
final bool _prismarineEngineTableVersions = DynamicLibrary.process()
    .providesSymbol(
      'InternalFlutterGpu_RenderPass_PrismarineSetFrameTableVersion',
    );

/// prismarine G21: whether render passes keep and replay draws
/// ([DrawRecords]) on the running engine and backend, Metal or Vulkan. Ask
/// after the first use of [gpuContext].
bool get prismarineKeptDrawsSupported =>
    _prismarineEngineKeptDraws &&
    (_prismarineFeaturesNative() & (1024 | 262144)) == (1024 | 262144);

/// Records of draws that the engine keeps. A pass appends each draw that it
/// sends while it records into the list ([PrismarineRenderPassKept.record]).
/// A record holds everything that the draw sent and keeps its buffers,
/// textures and pipeline alive. Lists share records.
base class DrawRecords extends NativeFieldWrapperClass1 {
  /// Makes an empty list.
  DrawRecords() {
    _initialize();
  }

  late final Pointer<Void> _prismarineSelf = _prismarinePointerOf(this);

  /// The number of records.
  int get length => _drawRecordsLength(_prismarineSelf);

  /// Removes every record from this list.
  void clear() => _drawRecordsClear(_prismarineSelf);

  /// Returns 0 when record [i] of this list sends what record [j] of [other]
  /// sends, -1 for an index out of range, else the first part that differs:
  /// 1 the pipeline, 2 the number of bindings, 3 the vertex buffers, 4 the
  /// index buffer, 5 the counts, 6 the indirect buffer, 7 the stencil
  /// reference and 8 the viewport or the scissor. Binding k gives
  /// 100 + 100 k + 10 kind + what differs, the kinds being a uniform block,
  /// a texture with its sampler, a storage buffer, a texel buffer, a texture
  /// and a sampler and what differs 1 the kind or stage, 2 the slot, 3 the
  /// place in the frame table, 4 the buffer, 5 the range, 6 the texture, 7
  /// the sampler and 8 the format. A buffer of a frame table counts by its
  /// place in the table.
  int same(int i, DrawRecords other, int j) =>
      _drawRecordsSame(_prismarineSelf, i, other._prismarineSelf, j);

  @Native<Void Function(Handle)>(
    symbol: 'InternalFlutterGpu_DrawList_Initialize',
  )
  external void _initialize();
}

/// prismarine G25: whether render passes send a whole list of records as one
/// kept unit ([PrismarineRenderPassWhole.replayWhole]) on the running engine
/// and backend, Vulkan only. Ask after the first use of [gpuContext].
bool get prismarinePassRecordsSupported =>
    _prismarineEnginePassRecords &&
    (_prismarineFeaturesNative() & (1024 | 4194304)) == (1024 | 4194304);

// Whether the engine keeps whole passes (patch 0052).
final bool _prismarineEnginePassRecords = DynamicLibrary.process()
    .providesSymbol('InternalFlutterGpu_RenderPass_PrismarineReplayWhole');

/// prismarine G25: the kept units of a render pass whose draws are all sent
/// again ([PrismarineRenderPassWhole.replayWhole]). The engine keeps up to
/// four units, one for each set of buffers that the frame table places of
/// the records hold.
base class PassRecords extends NativeFieldWrapperClass1 {
  /// Makes an empty set of units.
  PassRecords() {
    _initialize();
  }

  late final Pointer<Void> _prismarineSelf = _prismarinePointerOf(this);

  @Native<Void Function(Handle)>(
    symbol: 'InternalFlutterGpu_PassRecords_Initialize',
  )
  external void _initialize();
}

/// prismarine G25: whole passes sent as one kept unit.
extension PrismarineRenderPassWhole on RenderPass {
  /// Sends every record of [from] as the whole content of this pass, from the
  /// unit of [into] for the buffers that the frame table holds now. The first
  /// such call for these buffers records the unit. Appends the records to the
  /// list that the pass records into. Returns false and sends nothing when
  /// the pass sent anything before or a record cannot go into a unit. The
  /// caller then sends the records with [PrismarineRenderPassKept.replay].
  bool replayWhole(DrawRecords from, PassRecords into) =>
      _renderPassReplayWhole(
        _prismarineSelf,
        from._prismarineSelf,
        into._prismarineSelf,
      ) !=
      0;
}

@Native<Int Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)>(
  symbol: 'InternalFlutterGpu_RenderPass_PrismarineReplayWhole',
  isLeaf: true,
)
external int _renderPassReplayWhole(
  Pointer<Void> pass,
  Pointer<Void> list,
  Pointer<Void> records,
);

/// prismarine G21: kept draws on a render pass.
extension PrismarineRenderPassKept on RenderPass {
  /// Gives the pass the buffers of this frame that take turns, such as the
  /// copies of a buffer that frames in flight hold, in an order that the
  /// caller keeps from frame to frame. A record keeps such a buffer as its
  /// place in this list and a replay binds the buffer at that place in the
  /// list of its own pass. A null entry is a place without a buffer in this
  /// frame, and a record that binds it is not replayed. [scratch] holds the
  /// pointers and must have room for every entry.
  void setFrameTable(List<DeviceBuffer?> buffers, Uint64List scratch) {
    for (var i = 0; i < buffers.length; i++) {
      scratch[i] = buffers[i]?._prismarineSelf.address ?? 0;
    }
    _renderPassSetFrameTable(_prismarineSelf, scratch.address, buffers.length);
  }

  /// As [setFrameTable] for a table that the caller names by [version], 0 or
  /// more. The passes that give the version of the last table share it, and
  /// [buffers] are read only for another version. The caller gives a new
  /// version whenever a place holds another buffer. On an engine without
  /// shared tables each pass makes its own.
  void setFrameTableVersion(
    List<DeviceBuffer?> buffers,
    Uint64List scratch,
    int version,
  ) {
    if (!_prismarineEngineTableVersions) {
      setFrameTable(buffers, scratch);
      return;
    }
    if (version != _tableVersionFilled ||
        !identical(scratch, _tableScratchFilled)) {
      for (var i = 0; i < buffers.length; i++) {
        scratch[i] = buffers[i]?._prismarineSelf.address ?? 0;
      }
      _tableVersionFilled = version;
      _tableScratchFilled = scratch;
    }
    _renderPassSetFrameTableVersion(
      _prismarineSelf,
      scratch.address,
      buffers.length,
      version,
    );
  }

  /// Appends each draw that follows to [into], until [stopRecording].
  void record(DrawRecords into) =>
      _renderPassBeginRecording(_prismarineSelf, into._prismarineSelf);

  /// Ends the recording of [record].
  void stopRecording() => _renderPassEndRecording(_prismarineSelf);

  /// Sends records [first] to [first] + [count] - 1 of [from] again, with
  /// their pipelines, bindings and counts, and appends them to the list that
  /// the pass records into. The bindings and state that the caller set on
  /// the pass stay as they were. Returns the number of records sent before
  /// one failed, such as a record whose frame table place this pass lacks.
  int replay(DrawRecords from, int first, int count) => _renderPassReplayRange(
    _prismarineSelf,
    from._prismarineSelf,
    first,
    count,
  );
}

@Native<Int Function(Pointer<Void>)>(
  symbol: 'InternalFlutterGpu_DrawList_GetLength',
  isLeaf: true,
)
external int _drawRecordsLength(Pointer<Void> list);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'InternalFlutterGpu_DrawList_Clear',
  isLeaf: true,
)
external void _drawRecordsClear(Pointer<Void> list);

@Native<Int Function(Pointer<Void>, Int, Pointer<Void>, Int)>(
  symbol: 'InternalFlutterGpu_DrawList_PrismarineSame',
  isLeaf: true,
)
external int _drawRecordsSame(Pointer<Void> a, int i, Pointer<Void> b, int j);

// The version whose addresses the scratch of the last call holds, and that
// scratch.
int _tableVersionFilled = -1;
Uint64List? _tableScratchFilled;

@Native<Void Function(Pointer<Void>, Pointer<Uint64>, Int, Int64)>(
  symbol: 'InternalFlutterGpu_RenderPass_PrismarineSetFrameTableVersion',
  isLeaf: true,
)
external void _renderPassSetFrameTableVersion(
  Pointer<Void> pass,
  Pointer<Uint64> buffers,
  int count,
  int version,
);

@Native<Void Function(Pointer<Void>, Pointer<Uint64>, Int)>(
  symbol: 'InternalFlutterGpu_RenderPass_PrismarineSetFrameTable',
  isLeaf: true,
)
external void _renderPassSetFrameTable(
  Pointer<Void> pass,
  Pointer<Uint64> buffers,
  int count,
);

@Native<Void Function(Pointer<Void>, Pointer<Void>)>(
  symbol: 'InternalFlutterGpu_RenderPass_BeginRecording',
  isLeaf: true,
)
external void _renderPassBeginRecording(Pointer<Void> pass, Pointer<Void> list);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'InternalFlutterGpu_RenderPass_EndRecording',
  isLeaf: true,
)
external void _renderPassEndRecording(Pointer<Void> pass);

@Native<Int Function(Pointer<Void>, Pointer<Void>, Int, Int)>(
  symbol: 'InternalFlutterGpu_RenderPass_PrismarineReplayRange',
  isLeaf: true,
)
external int _renderPassReplayRange(
  Pointer<Void> pass,
  Pointer<Void> list,
  int first,
  int count,
);
