import 'dart:collection';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:prismarine_kept/prismarine_kept.dart';

import 'frame_plan.dart';
import 'plan_codec.dart';

/// Reads the messages of a [PlanWriter] in the order written. Every message
/// must be read, since each may hold objects for the next messages.
class PlanReader {
  final _objects = <Object?>[];
  final _table = PlanIds();
  late PlanMessage _m;
  int _i = 0, _d = 0;

  /// The string table of the writer, the strings by id.
  final _strings = <String>[];

  /// Returns the plan and the draws of [m]. The plan is null when no camera
  /// showed.
  (FramePlan?, List<DrawPlan>) read(PlanMessage m) {
    _m = m;
    _i = _d = 0;
    if (_int() != 0) _strings.clear();
    _strings.addAll(m.strings);
    final plan = _int() == 0 ? null : _plan();
    final draws = [for (var n = _int(); n > 0; n--) _draw()];
    for (final id in m.dropped) {
      if (_backings.isNotEmpty) _backings.remove(_objects[id]);
      _objects[id] = null;
      _table.free(id);
    }
    return (plan, draws);
  }

  /// The rows of each pass as the writer sent them, by pass and row id in
  /// the writer's order, with the set last made of them.
  final _rowTables = <String, KeptMap<int, DrawPlan>>{};
  final _rowSets = <String, RowSet>{};

  /// Returns the rows of [pass] as PlanWriter._rows sent them. The table
  /// takes the changes of this message. The set is made again only when
  /// something changed.
  RowSet? _rows(String pass) {
    final mode = _int();
    if (mode == 0) return null;
    // A row that moves goes to the end in place, without a rehash.
    final table = _rowTables[pass] ??= KeptMap();
    final bounds = _rowBounds[pass] ??= {};
    if (mode == 2) {
      table.clear();
      bounds.clear();
    }
    var changed = mode == 2;
    final ids = _rowIds..clear();
    for (var n = _int(); n > 0; n--) {
      final id = _int();
      table[id] = _draw();
      ids.add(id);
      changed = true;
    }
    for (var n = _int(); n > 0; n--) {
      final id = _int();
      table.remove(id);
      bounds.remove(id);
      changed = true;
    }
    // The ids in the writer's order, when its id list changed: each row
    // moves to the end of the table in turn.
    for (var n = _int(); n > 0; n--) {
      final id = _int();
      table[id] = table.remove(id)!;
      changed = true;
    }
    final hasBounds = _int() == 1;
    if (hasBounds) {
      // Filled directly, without a list of boxed doubles per row.
      for (var i = 0; i < ids.length; i++) {
        final b = bounds[ids[i]] ??= Float32List(10);
        for (var k = 0; k < 10; k++) {
          b[k] = _double();
        }
      }
    }
    final n = _int();
    Float32List? params;
    if (n >= 0) {
      params = Float32List(n);
      for (var k = 0; k < n; k++) {
        params[k] = _double();
      }
    }
    var had = _rowSets[pass];
    if (had == null || changed) {
      final keys = table.keys.toList(growable: false);
      Float32List? all;
      if (hasBounds) {
        all = Float32List(keys.length * 10);
        for (var i = 0; i < keys.length; i++) {
          all.setAll(i * 10, bounds[keys[i]]!);
        }
      }
      had = RowSet(keys, table.values.toList(growable: false), bounds: all);
    }
    return _rowSets[pass] = params == null
        ? had
        : (RowSet(had.ids, had.plans, bounds: had.bounds, params: params)
            ..keepDrawsOf(had));
  }

  final _rowIds = KeptList<int>();

  /// The bounds of the rows of each pass as sent, by pass and row id.
  final _rowBounds = <String, Map<int, Float32List>>{};

  /// The number of objects in the table now.
  int get tableSize => _objects.where((o) => o != null).length;

  int _int() => _m.ints[_i++];
  double _double() => _m.doubles[_d++];
  String _string() => _strings[_int()];
  bool _flag() => _int() != 0;

  String? _stringOrNull() {
    final k = _int();
    return k < 0 ? null : _strings[k];
  }

  int? _intOrNull() => _flag() ? _int() : null;

  List<double>? _doubleList() {
    final n = _int();
    if (n < 0) return null;
    return [for (var k = 0; k < n; k++) _double()];
  }

  Float32List? _floats() {
    final n = _int();
    if (n < 0) return null;
    // alloc: the constants of a draw sent whole, read with the draw
    final v = Float32List(n);
    for (var k = 0; k < n; k++) {
      v[k] = _double();
    }
    return v;
  }

  List<String> _stringList() => [for (var n = _int(); n > 0; n--) _string()];

  T _keep<T extends Object>(T o) {
    final id = _table.take();
    while (_objects.length <= id) {
      _objects.add(null);
    }
    _objects[id] = o;
    return o;
  }

  /// Reads the tag of the next value. For null ([tagNull]) and an object read
  /// before ([tagRef]) the value is [_found]. The value of any other tag is
  /// read by the `…Of(tag)` of the reader and passed to [_done].
  int _tag() {
    final tag = _int();
    _found = tag == tagRef ? _objects[_int()] : null;
    return tag;
  }

  Object? _found;

  /// Returns [o], read for [tag]. Keeps [o] by id when the writer keeps
  /// objects of its kind.
  T _done<T extends Object>(int tag, T o) => switch (tag) {
    tagBytes ||
    tagNative ||
    tagGrown ||
    tagRole ||
    tagSampler ||
    tagFile ||
    tagConstant ||
    tagRegisters => _keep(o),
    _ => o,
  };

  Uint8List? _block() {
    final tag = _tag();
    if (tag <= tagRef) return _found as Uint8List?;
    return _done(tag, _blockOf(tag));
  }

  Uint8List _blockOf(int tag) {
    if (tag == tagRole) return FrameRole(_string()).block;
    if (tag == tagNative) {
      // The block is in the store of the writer and is read in place without
      // a copy or a finalizer. The writer frees it once it is released.
      final address = _int(), length = _int();
      return Pointer<Uint8>.fromAddress(address).asTypedList(length);
    }
    if (tag == tagGrown) return _grownOf();
    _expect(tag, tagBytes);
    return _m.bytes[_int()];
  }

  /// The grown blocks of the plan being read, by the block they grew from.
  Map<Uint8List, Uint8List> _grownNow = const {};

  /// The buffer that holds each grown block read, with room to grow, by the
  /// longest block read over it. Bytes past that block are free.
  final _backings = HashMap<Uint8List, Uint8List>.identity();

  // alloc-cold: a block grown since it was sent
  /// Reads a block as the block that it grew from and the added bytes. The
  /// block is a view of a buffer that the added bytes are written into, past
  /// the end of the block that it grew from.
  Uint8List _grownOf() {
    final from = _objects[_int()]! as Uint8List;
    final added = _m.bytes[_int()];
    final n = from.length, length = n + added.length;
    var backing = _backings.remove(from);
    if (backing == null || backing.length < length) {
      // alloc: room for the block to grow by half its length again
      backing = Uint8List(length + (length >> 1))..setRange(0, n, from);
    }
    backing.setRange(n, length, added);
    // alloc: a view per grown block
    final b = Uint8List.sublistView(backing, 0, length);
    _backings[b] = backing;
    _grownNow[b] = from;
    return b;
  }

  void _expect(int tag, int want) {
    if (tag != want) {
      throw StateError('plan message: tag $tag where $want belongs');
    }
  }

  /// The targets of the last plan. A plan with the same targets reuses
  /// them.
  Map<String, TargetSpec>? _lastTargets;

  /// Returns the buffers of the plan. The map of the last plan is returned
  /// again while every entry has the same name, size and object of initial
  /// bytes.
  Map<String, BufferSpec> _buffers() {
    final n = _int();
    final names = _bufferNames..clear(), sizes = _bufferSizes..clear();
    final initials = _bufferInitials..clear();
    // The low bit of a size is the read-back flag.
    for (var k = 0; k < n; k++) {
      names.add(_string());
      initials.add(_block());
      sizes.add(_int());
    }
    final last = _lastBuffers;
    if (last != null && last.length == n) {
      var k = 0, same = true;
      for (final name in last.keys) {
        final spec = last[name]!;
        if (!identical(name, names[k]) ||
            spec.size << 1 | (spec.readBack ? 1 : 0) != sizes[k] ||
            !identical(spec.initial, initials[k])) {
          same = false;
          break;
        }
        k++;
      }
      if (same) return last;
    }
    final out = <String, BufferSpec>{
      for (var k = 0; k < n; k++)
        names[k]: BufferSpec(
          sizes[k] >> 1,
          initial: initials[k],
          readBack: sizes[k] & 1 != 0,
        ),
    };
    return _lastBuffers = out;
  }

  Map<String, BufferSpec>? _lastBuffers;
  final _bufferNames = KeptList<String>(), _bufferSizes = KeptList<int>();
  final _bufferInitials = KeptList<Uint8List?>();

  FramePlan _plan() {
    final grown = _grownNow = _grownMaps[_plans % 3]..clear();
    final count = _int();
    final Map<String, TargetSpec> targets;
    if (count < 0) {
      // The last targets of the writer again, as the same map object.
      targets = _lastTargets!;
    } else {
      targets = <String, TargetSpec>{};
      for (var n = count; n > 0; n--) {
        final name = _string();
        targets[name] = _targetSpec();
      }
    }
    _lastTargets = targets;
    final buffers = _buffers();
    final frameBlocks = _roles(_plans++);
    // The stamps follow the turn of the role maps.
    final retained = _retainMaps[(_plans - 1) % 3]..clear();
    for (var n = _int(); n > 0; n--) {
      final pass = _string();
      retained[pass] = _int();
    }
    // The passes are read into scratch. The list of the last plan is used
    // again while it holds the same passes.
    final scratch = _passScratch..clear();
    newPasses = 0;
    for (var n = _int(), k = 0; k < n; k++) {
      scratch.add(_pass(k));
    }
    final passes = _lastPasses = keptCopyOf(_lastPasses, scratch);
    return FramePlan(
      targets,
      passes,
      buffers: buffers,
      frameBlocks: frameBlocks,
      retained: retained,
      grownBlocks: grown,
      fixedBlocks: true,
    );
  }

  /// Reads the [draws] of a kept pass whole in place, shortened or grown.
  void _reshapeDraws(List<DrawPlan> draws) {
    final n = _int();
    if (draws.length > n) draws.length = n;
    for (var k = 0; k < n; k++) {
      final d = _draw();
      if (k < draws.length) {
        draws[k] = d;
      } else {
        draws.add(d);
      }
    }
  }

  /// The role maps, three in turn as on the writer. The map of a plan
  /// holds until the third plan after it. A map keeps its rows from plan to
  /// plan.
  final _roleMaps = [
    RoleMap()..begin(0),
    RoleMap()..begin(0),
    RoleMap()..begin(0),
  ];

  /// The roles of the last plan and their bytes.
  final _heldRoles = RoleMap()..begin(0);

  /// The roles that each of the last three plans sent, by role id, in the
  /// role maps' turn.
  final _sentRoles = [KeptList<int>(), KeptList<int>(), KeptList<int>()];

  /// The plan that last sent every role.
  int _wholeAt = -3;

  /// Returns the role map of plan [k]. A plan sends every role or the
  /// roles that changed since the plan before, a role that left without
  /// bytes. The map of plan [k] held the roles of plan k - 3. It takes the
  /// roles sent by the plans since, with their bytes as held now.
  Map<Uint8List, Uint8List> _roles(int k) {
    final whole = _int() == 1;
    final sent = _sentRoles[k % 3]..clear();
    final held = _heldRoles;
    if (whole) {
      held.clear();
      _wholeAt = k;
    }
    for (var n = _int(); n > 0; n--) {
      final key = _block()!;
      final bytes = _block();
      final role = FrameRole.of(key);
      if (role == null) {
        // A key that is not a role's block comes only in a plan that sends
        // every role.
        held[key] = bytes!;
      } else if (bytes == null) {
        held.drop(role.id);
        sent.add(role.id);
      } else {
        held.give(role, bytes);
        sent.add(role.id);
      }
    }
    final map = _roleMaps[k % 3];
    if (k - 2 <= _wholeAt) {
      map.clear();
      _filling = map;
      held.forEach(_fillOne_);
      _filling = null;
      return map;
    }
    _takeHeld(map, _sentRoles[(k + 1) % 3]);
    _takeHeld(map, _sentRoles[(k + 2) % 3]);
    _takeHeld(map, sent);
    return map;
  }

  /// Puts the roles of [sent] into [map] with their bytes as held now.
  void _takeHeld(RoleMap map, List<int> sent) {
    final held = _heldRoles;
    for (var i = 0; i < sent.length; i++) {
      final id = sent[i];
      if (held.has(id)) {
        map.give(FrameRole.byId(id), held.bytesOf(id));
      } else {
        map.drop(id);
      }
    }
  }

  Map<Uint8List, Uint8List>? _filling;
  late final _fillOne_ = _fillOne;
  void _fillOne(Uint8List role, Uint8List bytes) => _filling![role] = bytes;
  // alloc: once per reader, as its three maps
  final _retainMaps = [
    // alloc: once per reader
    KeptMap<String, int>(),
    // alloc: once per reader
    KeptMap<String, int>(),
    // alloc: once per reader
    KeptMap<String, int>(),
  ];
  final _grownMaps = [
    KeptMap<Uint8List, Uint8List>.identity(),
    KeptMap<Uint8List, Uint8List>.identity(),
    KeptMap<Uint8List, Uint8List>.identity(),
  ];
  int _plans = 0;

  /// The render passes of the last plan read that the writer sent whole, as
  /// new objects.
  int newPasses = 0;
  final _passScratch = KeptList<PassPlan>();
  List<PassPlan>? _lastPasses;

  PassPlan _pass(int _) {
    final tag = _int();
    if (tag == tagRef) return _objects[_int()]! as PassPlan;
    if (tag == tagRenderEdit) {
      // The kept pass with its changed draws put in place. The caches of its
      // runner see the new version.
      final pass = _objects[_int()]! as RenderPassPlan;
      for (var k = _int(); k > 0; k--) {
        final at = _int();
        pass.draws[at] = _draw();
      }
      pass.version++;
      return pass;
    }
    if (tag == tagRenderRows) {
      // The kept pass with its draws whole and the changes of its rows,
      // written in place. The caches of its runner see the new version.
      final pass = _objects[_int()]! as RenderPassPlan;
      _reshapeDraws(pass.draws);
      pass
        ..rows = _rows(pass.name)
        ..version += 1;
      return pass;
    }
    if (tag == tagRenderReshape) {
      // The kept pass with its draws whole, written in place, shortened or
      // grown. The caches of its runner see the new version.
      final pass = _objects[_int()]! as RenderPassPlan;
      _reshapeDraws(pass.draws);
      pass.version++;
      return pass;
    }
    final name = _string();
    if (tag == tagRender || tag == tagRenderKept) {
      final colors = [for (var k = _int(); k > 0; k--) _attachment()!];
      final depth = _attachment();
      final draws = [for (var k = _int(); k > 0; k--) _draw()];
      final r = RenderPassPlan(name, colors, depth, draws)..rows = _rows(name);
      newPasses++;
      return tag == tagRenderKept ? _keep(r) : r;
    }
    if (tag != tagDispatchKept) _expect(tag, tagDispatch);
    final shader = _string();
    final groups = [for (var k = _int(); k > 0; k--) _int()];
    final resources = _resources();
    final c = DispatchPlan(
      name,
      shader,
      groups,
      resources,
      indirect: _bufferRef(),
    );
    return tag == tagDispatchKept ? _keep(c) : c;
  }

  TargetSpec _targetSpec() {
    final tag = _tag();
    if (tag <= tagRef) return _found as TargetSpec;
    return _done(tag, _targetSpecOf(tag));
  }

  TargetSpec _targetSpecOf(int tag) {
    _expect(tag, tagTargetSpec);
    final w = _int(), h = _int();
    final format = _string();
    final layers = _int(), mips = _int(), samples = _int(), bits = _int();
    return TargetSpec(
      w,
      h,
      format,
      layers: layers,
      mips: mips,
      samples: samples,
      storage: bits & 1 != 0,
      volume: bits & 2 != 0,
      initial: bits & 4 != 0 ? _block() : null,
    );
  }

  Attachment? _attachment() {
    final tag = _tag();
    if (tag <= tagRef) return _found as Attachment?;
    return _done(tag, _attachmentOf(tag));
  }

  Attachment _attachmentOf(int tag) {
    _expect(tag, tagAttachment);
    final target = _string();
    final mip = _int(), layer = _int();
    final srgb = _flag();
    final clear = _doubleList();
    final depth = _flag() ? _double() : null;
    return Attachment(
      target,
      mip: mip,
      layer: layer,
      srgb: srgb,
      clear: clear,
      clearDepth: depth,
      clearStencil: _intOrNull(),
    );
  }

  DrawPlan _draw() {
    final tag = _int();
    if (tag == tagRef) return _objects[_int()]! as DrawPlan;
    if (tag != tagDrawKept) _expect(tag, tagDraw);
    final vertex = _string();
    final pixel = _stringOrNull();
    final geometry = _geometry();
    final state = _state();
    final viewport = _doubleList()!;
    final vr = _resources(), pr = _resources();
    final draw = DrawPlan(
      vertex: vertex,
      pixel: pixel,
      geometry: geometry,
      state: state,
      viewport: viewport,
      vertexResources: vr,
      pixelResources: pr,
      label: _string(),
      stencilRef: _int(),
      constants: _floats(),
    );
    return tag == tagDrawKept ? _keep(draw) : draw;
  }

  StageResources _resources() {
    // An empty kind shares one constant map, since nothing writes the
    // resources of a read plan. Most draws bind no storage and few samplers.
    var n = _int();
    final blocks = n == 0 ? const <String, Uint8List>{} : <String, Uint8List>{};
    for (; n > 0; n--) {
      final name = _string();
      blocks[name] = _block()!;
    }
    n = _int();
    final textures = n == 0
        ? const <String, TextureRef>{}
        : <String, TextureRef>{};
    for (; n > 0; n--) {
      final name = _string();
      textures[name] = _texture();
    }
    n = _int();
    final samplers = n == 0
        ? const <int, SamplerState>{}
        : <int, SamplerState>{};
    for (; n > 0; n--) {
      final slot = _int();
      samplers[slot] = _sampler();
    }
    n = _int();
    final storage = n == 0
        ? const <String, StorageRef>{}
        : <String, StorageRef>{};
    for (; n > 0; n--) {
      final name = _string();
      storage[name] = _storage();
    }
    return StageResources(
      blocks: blocks,
      textures: textures,
      samplers: samplers,
      storage: storage,
    );
  }

  TextureRef _texture() {
    final tag = _tag();
    if (tag <= tagRef) return _found as TextureRef;
    return _done(tag, _textureOf(tag));
  }

  TextureRef _textureOf(int tag) => switch (tag) {
    tagFile => FileTexture(_string(), srgb: _flag()),
    tagTarget => TargetTexture(
      _string(),
      mip: _int(),
      mips: _int(),
      layer: _int(),
      layers: _int(),
      srgb: _flag(),
    ),
    tagBufferTex => BufferTexture(_block()!, _string()),
    tagConstant => _constantTexture(),
    tagBufferTexRef => BufferTextureRef(_bufferRef()!),
    _ => throw StateError('plan message: tag $tag is no texture'),
  };

  ConstantTexture _constantTexture() {
    final texel = _block()!;
    final format = _string();
    final type = _string();
    final w = _int(), h = _int();
    return ConstantTexture(
      format,
      texel,
      type: type,
      width: w == 0 ? null : w,
      height: h == 0 ? null : h,
    );
  }

  StorageRef _storage() {
    final tag = _tag();
    if (tag <= tagRef) return _found as StorageRef;
    return _done(tag, _storageOf(tag));
  }

  StorageRef _storageOf(int tag) => switch (tag) {
    tagBufferRef => _bufferRefFields(),
    tagInlineBuffer => InlineBuffer(
      _block()!,
      format: _stringOrNull(),
      constant: _int() == 1,
    ),
    tagImage => ImageRef(_string(), mip: _int(), layer: _int()),
    _ => throw StateError('plan message: tag $tag is no storage'),
  };

  BufferRef? _bufferRef() {
    final tag = _tag();
    if (tag <= tagRef) return _found as BufferRef?;
    return _done(tag, _bufferRefOf(tag));
  }

  BufferRef _bufferRefOf(int tag) {
    _expect(tag, tagBufferRef);
    return _bufferRefFields();
  }

  BufferRef _bufferRefFields() {
    final buffer = _string();
    final offset = _int();
    final size = _intOrNull();
    return BufferRef(
      buffer,
      offset: offset,
      size: size,
      format: _stringOrNull(),
    );
  }

  SamplerState _sampler() {
    final tag = _tag();
    if (tag <= tagRef) return _found as SamplerState;
    return _done(tag, _samplerOf(tag));
  }

  SamplerState _samplerOf(int tag) {
    _expect(tag, tagSampler);
    final bits = _int();
    final address = _stringList();
    final anisotropy = _int();
    final compare = _stringOrNull();
    final minLod = _double(), maxLod = _double(), lodBias = _double();
    return SamplerState(
      minLinear: bits & 1 != 0,
      magLinear: bits & 2 != 0,
      mipLinear: bits & 4 != 0,
      address: address,
      anisotropy: anisotropy,
      compare: compare,
      minLod: minLod,
      maxLod: maxLod,
      lodBias: lodBias,
      border: _string(),
    );
  }

  DrawState _state() {
    final tag = _tag();
    if (tag <= tagRef) return _found as DrawState;
    return _done(tag, _stateOf(tag));
  }

  DrawState _stateOf(int tag) {
    _expect(tag, tagState);
    final blends = [for (var n = _int(); n > 0; n--) _blend()];
    final stencil = _stencil();
    final cull = _string();
    final bits = _int();
    final depthFunc = _string();
    final bias = _double(), slope = _double(), clamp = _double();
    return DrawState(
      cull: cull,
      frontCounterClockwise: bits & 1 != 0,
      depthTest: bits & 2 != 0,
      depthWrite: bits & 4 != 0,
      depthFunc: depthFunc,
      blends: blends,
      depthBias: bias,
      slopeScaledDepthBias: slope,
      depthBiasClamp: clamp,
      topology: _string(),
      stencil: stencil,
    );
  }

  Blend _blend() {
    final tag = _tag();
    if (tag <= tagRef) return _found as Blend;
    return _done(tag, _blendOf(tag));
  }

  Blend _blendOf(int tag) {
    _expect(tag, tagBlend);
    final enabled = _flag();
    final color = _stringList(), alpha = _stringList();
    return Blend(
      enabled: enabled,
      color: color,
      alpha: alpha,
      writeMask: _int(),
    );
  }

  Stencil? _stencil() {
    final tag = _tag();
    if (tag <= tagRef) return _found as Stencil?;
    return _done(tag, _stencilOf(tag));
  }

  Stencil _stencilOf(int tag) {
    _expect(tag, tagStencil);
    final func = _string(), passOp = _string();
    return Stencil(
      func: func,
      passOp: passOp,
      readMask: _int(),
      writeMask: _int(),
    );
  }

  DrawGeometry _geometry() {
    final tag = _tag();
    if (tag <= tagRef) return _found as DrawGeometry;
    return _done(tag, _geometryOf(tag));
  }

  DrawGeometry _geometryOf(int tag) => switch (tag) {
    tagMesh => _mesh(),
    tagInline => _inlineGeometry(),
    tagScreen => ScreenGeometry(_int(), instances: _int()),
    _ => throw StateError('plan message: tag $tag is no geometry'),
  };

  InlineGeometry _inlineGeometry() {
    final bytes = _block()!;
    final indices = _block();
    final registers = _registers();
    final stride = _int(), count = _int();
    return InlineGeometry(
      bytes,
      stride,
      registers,
      count,
      instances: _int(),
      indices: indices,
    );
  }

  DrawMeshGeometry _mesh() {
    final mesh = _string();
    final ibuffer = _int(), first = _int(), count = _int();
    final instances = _int();
    final indirect = _bufferRef();
    final streams = <int, (BufferRef, int, String)>{};
    for (var n = _int(); n > 0; n--) {
      final register = _int();
      final ref = _bufferRef()!;
      final stride = _int();
      streams[register] = (ref, stride, _string());
    }
    return DrawMeshGeometry(
      mesh,
      ibuffer,
      first,
      count,
      instances: instances,
      indirect: indirect,
      streams: streams,
    );
  }

  Map<int, (String, int)> _registers() {
    final tag = _tag();
    if (tag <= tagRef) return _found as Map<int, (String, int)>;
    return _done(tag, _registersOf(tag));
  }

  Map<int, (String, int)> _registersOf(int tag) {
    _expect(tag, tagRegisters);
    final out = <int, (String, int)>{};
    for (var n = _int(); n > 0; n--) {
      final register = _int();
      final format = _string();
      out[register] = (format, _int());
    }
    return out;
  }
}
