// The cooked data on the GPU, with the cooked scenes and their pools and
// texture arrays, read on first use or ahead of it.
part of 'frame_runner.dart';

/// The cooked data for the passes drawn in pulled form, a cooked directory with
/// the programs in `shaders/` and per scene its pools, texture arrays and
/// `cooked.json`, loaded on first use.
class Pulled {
  Pulled(
    this.files,
    this.shaders,
    this.layout, {
    this.merged = const {},
    this.replaced = const {},
  });

  /// The textures that the runner's assets hold in place of the cooked ones,
  /// such as those of a texture pack, each with the form of its file. A
  /// cooked scene holds them in arrays of their own
  /// ([CookedScene.replacing]).
  final Map<String, TextureForm> replaced;

  /// The merged forms of draws' programs, by the draw's pixel program.
  final Map<String, MergedForm> merged;

  /// The cooked directory.
  final FileSource files;

  /// The names of the parts of a draw and the rows that the pulled passes
  /// fill.
  final PulledLayout layout;

  /// The render passes drawn in pulled form, those of the layout.
  Set<String> get passes => layout.passes;

  /// Whether render pass [name] is drawn in pulled form: one of [passes] or
  /// a pass the layout names by its start ([PulledLayout.pulls]).
  bool pulls(String name) => passes.contains(name) || layout.pulls(name);

  /// The pulled programs in `<root>/shaders`.
  final RenderAssets shaders;

  /// The cooked scenes by directory name, read on first use. A scene is let
  /// go once no open scene asked for it since a close and no draw holds it.
  final _scenes = LooseMap<String, _CookedSceneGpu>();

  /// The cooked scenes of each mesh stem in the order of the listing and each
  /// cooked scene by its lower-case name. A mesh cooked into two scenes has the
  /// same bytes in both.
  late final (Map<String, List<String>>, Map<String, String>) _cooked = () {
    final out = <String, List<String>>{}, names = <String, String>{};
    for (final name in files.folders('')) {
      final f = '$name/cooked.json';
      if (!files.exists(f)) continue;
      final j = _json(files.read(f));
      if (j['version'] != cookVersion) continue;
      names[name.toLowerCase()] = name;
      for (final stem in (j['meshes']! as Map).keys) {
        (out[stem as String] ??= []).add(name);
      }
    }
    return (out, names);
  }();

  /// The name of the scene file shown. A new draw takes a mesh cooked into
  /// it from its cooked scene before any other.
  String? shown;

  // alloc-cold: a draw's first pulled form.
  /// Returns the cooked scene of the mesh [stem] for a draw of [scene], or
  /// of the scene [shown] when [scene] is null. It is the own cooked scene of
  /// that scene when the mesh is cooked into it, else one already read, else
  /// the first listed. Each cooked scene holds every pool that its draws
  /// read. The first listed scene in directory order would make the draws of
  /// a scene read and hold the pools of other scenes.
  String? _sceneFor(String stem, String? scene) {
    final at = _cooked.$1[stem];
    if (at == null) return null;
    if (at.length == 1) return at[0];
    for (final want in [scene, shown]) {
      if (want == null) continue;
      final lower = want.toLowerCase();
      final n =
          _cooked.$2[lower.endsWith('.scene')
              ? lower.substring(0, lower.length - 6)
              : lower];
      if (n != null && at.contains(n)) return n;
    }
    for (final n in at) {
      if (_scenes.holds(n)) return n;
    }
    return at.first;
  }

  /// Returns the batch of the mesh [stem] that starts at the shipped index
  /// [start] with [count] indices, in its cooked scene for a draw of [scene]
  /// ([_sceneFor]), or null when it is not cooked.
  (_CookedSceneGpu, CookedBatch)? batch(
    String stem,
    int start,
    int count, {
    bool shadow = false,
    String? scene,
  }) {
    final name = _sceneFor(stem, scene);
    if (name == null) return null;
    final s = _scenes[name] ??= _gpuOf(
      name,
      _json(files.read('$name/cooked.json')),
    );
    final list = s.scene.meshes[stem];
    final b = list == null
        ? null
        : CookedBatch.at(list, start, count, shadow: shadow);
    return b == null ? null : (s, b);
  }

  /// Runs the next step of reading the cooked scene [name], the stem of a
  /// scene file, ahead of its first frame. The first step reads its JSON on
  /// the I/O thread. Each next step reads a pool on the I/O thread and
  /// copies it to the GPU, then the next steps load each texture array, as
  /// sRGB when it is stored so, in pieces of about [budgetMs]
  /// ([RenderAssets.textureSome]). The arrays of [replaced] textures load
  /// from [assets]. An array that no draw can read is left out. Returns true
  /// when it is all read or has no cooked data.
  Future<bool> sceneAhead(
    String name,
    RenderAssets assets, {
    double budgetMs = 2,
  }) async {
    if (!_cooked.$2.containsValue(name)) return true;
    final s = _scenes[name];
    if (s == null) {
      final bytes = await files.readAsync('$name/cooked.json');
      _scenes[name] ??= _gpuOf(name, _json(bytes));
      return false;
    }
    final step = _aheadAt[name] ?? 0;
    final pools = s.scene.pools.length;
    final load = s.loads ??= s.scene.used;
    if (step >= pools + load.length) return true;
    _aheadAt[name] = step + 1;
    if (step < pools) {
      await s.poolAhead(step);
    } else {
      final a = load[step - pools];
      final done = await (a.host ? assets : s.textures).textureSome(
        a.file,
        srgb: _srgbFormats.contains(a.vkFormat),
        layers: a.host ? a.layers : null,
        budgetMs: budgetMs,
      );
      // The same array again at the next step, unless a release reset it.
      if (!done && _aheadAt[name] == step + 1) _aheadAt[name] = step;
    }
    return false;
  }

  /// The next [sceneAhead] step of each cooked scene.
  final _aheadAt = <String, int>{};

  // alloc-cold: at a scene close's release.
  /// Lets go at once of the cooked scenes that a release loosened and whose
  /// buckets drew in no run since [before]. Such a scene is held only by
  /// draws that no frame draws, such as those of a closed scene that wait
  /// for a collection. Its pools would stay on the GPU until an old-space
  /// collection. A draw that uses one again makes its form again. Returns
  /// the names of the scenes.
  List<String> letGo(int before) {
    final out = <String>[];
    for (final (name, s) in _scenes.looseEntries) {
      if (s.lastRun >= before) continue;
      _scenes.remove(name);
      _aheadAt.remove(name);
      s.free();
      out.add(name);
    }
    return out;
  }

  /// Reads the cooked scene of the mesh [stem] for a draw of [scene], if not
  /// read, away from the frame of the UI isolate with the file read on the
  /// I/O thread. Reads the pool of its batch at [start] for [count] indices
  /// too. [batch] and the pass would otherwise read them synchronously at the
  /// first frame of a scene.
  Future<void> readAhead(
    String stem,
    int start,
    int count, {
    bool shadow = false,
    String? scene,
  }) async {
    final name = _sceneFor(stem, scene);
    if (name == null) return;
    if (_scenes[name] == null) {
      final bytes = await files.readAsync('$name/cooked.json');
      _scenes[name] ??= _gpuOf(name, _json(bytes));
    }
    final found = batch(stem, start, count, shadow: shadow, scene: scene);
    if (found == null) return;
    final (s, b) = found;
    await s.poolAhead(b.pool);
  }

  // alloc-cold: a cooked scene's first read.
  _CookedSceneGpu _gpuOf(String name, Map<String, Object?> json) =>
      _CookedSceneGpu(
        files.at(name),
        CookedScene.fromJson(json).replacing(replaced),
        shaders,
      );

  // alloc-cold: a cooked scene's first read.
  static Map<String, Object?> _json(Uint8List bytes) =>
      jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
}

/// The names of the parts of a plan's draws and the rows that the pulled
/// passes fill. The application that cooks the data gives them.
class PulledLayout {
  PulledLayout({
    required this.objectRow,
    required this.instanceRow,
    required this.passes,
    required this.cameraBlock,
    required this.objectBlock,
    required this.instanceBlock,
    required this.materialBaseBlock,
    required this.materialMainBlock,
    required this.materialTexturePrefix,
    this.materialTextures = const [],
    this.tablePrefix,
    this.keepOrder = false,
    this.unculled = const {},
    this.passPrefixes = const [],
    this.unculledPrefixes = const [],
    required this.uvTransforms,
    required this.cascadesBuffer,
    required this.frustumPlanes,
  });

  /// The rows of the objects and of the batches, which the cooked
  /// programs read.
  final RowLayout objectRow, instanceRow;

  /// The render passes drawn in pulled form.
  final Set<String> passes;

  /// The blocks of a draw that hold the camera, its object, its instance
  /// and its material's two parts.
  final String cameraBlock, objectBlock, instanceBlock;
  final String materialBaseBlock, materialMainBlock;

  /// The start of the names of the material textures, which the pulled
  /// passes read from texture arrays, followed by the input's number.
  final String materialTexturePrefix;

  /// The material textures by name, for programs that name them by their
  /// function: each one's layer slot is its place in the list. When it is
  /// empty, [materialTexturePrefix] and a number name them.
  final List<String> materialTextures;

  /// The start of the names of the textures of a table, followed by the
  /// place in the table, or null when no program reads a table. A program
  /// that declares them reads the array of each material input from the
  /// table of its bucket, at the place in the high 16 bits of the input's
  /// layer word.
  final String? tablePrefix;

  /// Whether the pulled draws keep the plan's order: a bucket then holds one
  /// run of draws with the same key, not every draw of the key. A game
  /// whose opaque draws test depth less-or-equal without a depth prepass
  /// needs it, as the last draw wins a tie of depth.
  final bool keepOrder;

  /// The passes of [passes] whose draws have cameras of their own, such as a
  /// shadow atlas with a camera per tile: one view's planes would cull them
  /// wrongly, so their buckets draw every cluster.
  final Set<String> unculled;

  /// The starts of the names of further passes drawn in pulled form: the
  /// passes an application names per scene, such as a UI scene's own main
  /// pass (`main <scene>`). Each takes its camera from its own draws.
  final List<String> passPrefixes;

  /// The starts of the names of passes of [passPrefixes] whose draws have
  /// cameras of their own, as the passes of [unculled] have. An example is a
  /// pass per light that draws each face of the light's shadow map with the
  /// face's camera.
  final List<String> unculledPrefixes;

  /// Returns true when the buckets of pass [name] draw every cluster, for a
  /// pass of [unculled] and one that starts with one of [unculledPrefixes].
  /// It allocates nothing, as every pulled pass of every frame asks it.
  bool isUnculled(String name) {
    if (unculled.contains(name)) return true;
    for (var i = 0; i < unculledPrefixes.length; i++) {
      if (name.startsWith(unculledPrefixes[i])) return true;
    }
    return false;
  }

  /// Whether pass [name] is drawn in pulled form: one of [passes] or one
  /// that starts with one of [passPrefixes]. It allocates nothing, as every
  /// pass of every frame asks it.
  bool pulls(String name) {
    if (passes.contains(name)) return true;
    for (var i = 0; i < passPrefixes.length; i++) {
      if (name.startsWith(passPrefixes[i])) return true;
    }
    return false;
  }

  /// Returns true when a pulled bucket binds the block [name] of a draw's
  /// stage from its first draw. [record] is the stage's pulled program. The
  /// bucket binds a block that [record] declares and that is not one of
  /// [rowBlocks]. Draws that differ only in a block that no bucket binds
  /// share a bucket.
  // alloc-cold: a draw's first pulled form.
  bool bindsBlock(ShaderRecord? record, String name) {
    if (record == null || rowBlocks.contains(name)) return false;
    for (final b in record.blocks) {
      if (b.name == name) return true;
    }
    return false;
  }

  /// Returns true when a pulled bucket binds the texture [name] of a draw's
  /// stage from its first draw. [record] is the stage's pulled program. The
  /// bucket binds a texture that [record] declares and that is not a
  /// material texture.
  // alloc-cold: a draw's first pulled form.
  bool bindsTexture(ShaderRecord? record, String name) {
    if (record == null || isMaterialTexture(name)) return false;
    for (final t in record.textures) {
      if (t.name == name) return true;
    }
    return false;
  }

  /// Whether [name] is a material texture. It allocates nothing, as the
  /// binds of every frame ask it.
  bool isMaterialTexture(String name) => materialTextures.isNotEmpty
      ? materialTextures.contains(name)
      : name.startsWith(materialTexturePrefix);

  /// Returns the layer slot of the material texture [name], or -1 when
  /// [name] is not a material texture.
  // alloc-cold: a draw's first pulled form.
  int materialTextureSlot(String name) {
    if (materialTextures.isNotEmpty) return materialTextures.indexOf(name);
    if (!name.startsWith(materialTexturePrefix)) return -1;
    return int.tryParse(name.substring(materialTexturePrefix.length)) ?? -1;
  }

  /// The instance row's texture coordinate transforms, one vec4 each in a
  /// row. They stay at identity, as the cooked texture coordinates carry
  /// them.
  final List<String> uvTransforms;

  /// The frame buffer that holds the cascades of the key light's shadows.
  final String cascadesBuffer;

  /// All of [cascadesBuffer], made once.
  late final BufferRef cascadesRef = BufferRef(cascadesBuffer);

  /// The six planes of a view, as the builder computes them, left, right,
  /// bottom, top, near and far, each a unit normal and a distance, from the
  /// view-projection matrix of 16 floats in the camera block.
  final List<double> Function(List<double> viewProjection) frustumPlanes;

  /// The blocks that a pulled draw reads from its rows, not from its bucket.
  late final Set<String> rowBlocks = {
    objectBlock,
    instanceBlock,
    materialBaseBlock,
    materialMainBlock,
  };
}

/// One cooked scene on the GPU with the index and stream buffers of its
/// pools and its texture arrays, made on first use.
class _CookedSceneGpu {
  // alloc-cold: a cooked scene's first use.
  _CookedSceneGpu(this.files, this.scene, RenderAssets shaders)
    : textures = shaders.atSource(files);

  /// The cooked scene's directory.
  final FileSource files;
  final CookedScene scene;

  /// The last run in which one of its buckets drew, set by the prepare of
  /// [_RunnerPulled].
  int lastRun = 0;

  /// True after [Pulled.letGo]. Its buffers are gone. A draw whose pulled
  /// form uses it makes its form again.
  bool dead = false;

  // alloc-cold: once per cooked scene let go.
  /// Lets go of the device buffers of its pools now (G17), not when a
  /// collection finds the last draw that used it gone.
  void free() {
    dead = true;
    _pulledScenesFreed++;
    for (final p in _pools.values) {
      p.indices.buffer.prismarineRelease();
      for (final v in p.streams.values) {
        v.buffer.prismarineRelease();
      }
    }
    _pools.clear();
  }

  /// The arrays that [Pulled.sceneAhead] loads, listed at its first step.
  List<CookedArray>? loads;

  /// Loads the arrays as textures of the cooked scene's directory.
  final RenderAssets textures;
  final _pools = <int, _PoolGpu>{};

  _PoolGpu pool(int i) => _pools[i] ?? (_pools[i] = _makePool(i));

  /// Makes the pool [i] with its file read on the I/O thread
  /// ([Pulled.readAhead]). A compressed pool is inflated by the archive
  /// library on one of its threads into native memory, then compacted on a
  /// worker from that memory. The native bytes are freed once the pool is on
  /// the GPU.
  Future<void> poolAhead(int i) async {
    if (_pools.containsKey(i)) return;
    final path = scene.pools[i].file;
    final vertexCount = scene.pools[i].vertexCount;
    final batches = _batchesOf(i);
    if (!path.endsWith('.gz')) {
      final bytes = await files.readAsync(path);
      _pools[i] ??= _poolOf(
        compactPoolParts(cookedPoolParts(bytes), vertexCount, batches),
      );
      return;
    }
    final glb = await gunzipOwnedAsync(await files.readAsync(path));
    try {
      if (_pools.containsKey(i)) return;
      final at = glb.address, n = glb.bytes.length;
      // A large pool takes tens of milliseconds to compact.
      final c = await Isolate.run(
        () => _compactAt(at, n, vertexCount, batches),
      );
      _pools[i] ??= _poolOf(_partsOver(glb.bytes, c));
    } finally {
      glb.free();
    }
  }

  /// Compacts the pool GLB of [length] bytes in native memory at [address],
  /// which the caller holds until this returns. Gives the parts that stay in
  /// the GLB as byte ranges of it and a compacted stream as a list of its
  /// own.
  static _CompactAt _compactAt(
    int address,
    int length,
    int vertexCount,
    Int64List batches,
  ) {
    final glb = Pointer<Uint8>.fromAddress(address).asTypedList(length);
    final parts = cookedPoolParts(glb);
    final c = compactPoolParts(parts, vertexCount, batches);
    final compacted = !identical(c.parts, parts);
    (int, int) range(Uint8List b) => (b.offsetInBytes, b.length);
    return (
      indices: range(c.parts.indices),
      streams: {
        for (final MapEntry(:key, :value) in c.parts.streams.entries)
          key: compacted ? value : range(value),
      },
      bases: c.bases,
    );
  }

  /// The parts of [c] over the pool GLB [glb] that it was compacted from.
  static ({PoolParts parts, Map<int, int> bases}) _partsOver(
    Uint8List glb,
    _CompactAt c,
  ) {
    Uint8List part(Object p) => switch (p) {
      (final int at, final int n) => Uint8List.sublistView(glb, at, at + n),
      final Uint8List b => b,
      _ => throw StateError('a pool part is a byte range or bytes'),
    };
    return (
      parts: (
        indices: part(c.indices),
        streams: {
          for (final MapEntry(:key, :value) in c.streams.entries)
            key: part(value),
        },
      ),
      bases: c.bases,
    );
  }

  // alloc-cold: a pool's first use.
  /// The first index, index count and base vertex of each batch of pool
  /// [i], for [compactPoolParts].
  Int64List _batchesOf(int i) {
    final out = <int>[];
    for (final list in scene.meshes.values) {
      for (final b in list) {
        if (b.pool == i) out.addAll([b.firstIndex, b.indexCount, b.baseVertex]);
      }
    }
    return Int64List.fromList(out);
  }

  // The miss path is a method of its own. An inline closure that captures
  // the key would allocate a context on every call.
  // alloc-cold: a pool's first use.
  _PoolGpu _makePool(int i) {
    final path = scene.pools[i].file;
    final vertexCount = scene.pools[i].vertexCount;
    if (!path.endsWith('.gz')) {
      return _poolOf(
        compactPoolParts(
          cookedPoolParts(files.read(path)),
          vertexCount,
          _batchesOf(i),
        ),
      );
    }
    final glb = gunzipOwned(files.read(path));
    try {
      return _poolOf(
        compactPoolParts(
          cookedPoolParts(glb.bytes),
          vertexCount,
          _batchesOf(i),
        ),
      );
    } finally {
      glb.free();
    }
  }

  // alloc-cold: a pool's first use.
  /// The device buffers of a pool's parts [c] without the vertices that no
  /// batch reads.
  static _PoolGpu _poolOf(({PoolParts parts, Map<int, int> bases}) c) {
    gpu.BufferView view(Uint8List b) {
      final bytes = b.isEmpty ? Uint8List(16) : b;
      gpu.GpuMemory.tag = 'buffer.pulledPool';
      final buf = _staticBuffer(bytes);
      gpu.GpuMemory.tag = null;
      return gpu.BufferView(buf, offsetInBytes: 0, lengthInBytes: bytes.length);
    }

    return _PoolGpu(view(c.parts.indices), {
      for (final MapEntry(:key, :value) in c.parts.streams.entries)
        key: view(value),
    }, c.bases);
  }
}

/// A pool compacted on a worker: each part a byte range of the pool's GLB,
/// `(offset, length)`, or a compacted stream's own bytes.
typedef _CompactAt = ({
  Object indices,
  Map<String, Object> streams,
  Map<int, int> bases,
});

class _PoolGpu {
  _PoolGpu(this.indices, this.streams, this._bases);
  final gpu.BufferView indices;

  /// The new base vertex of each cooked one whose vertices moved when the
  /// vertices that no batch reads were left out ([compactPoolParts]).
  final Map<int, int> _bases;

  /// The base vertex that a batch of cooked base vertex [base] reads with.
  int baseVertexOf(int base) => _bases[base] ?? base;

  /// The streams by name, such as `POSITION`, `UV5` and `_COLOR_1`.
  final Map<String, gpu.BufferView> streams;

  /// The results of [_poolStream] by storage name.
  final byStorage = <String, gpu.BufferView>{};
}

/// The Vulkan sRGB formats among those of the cooked arrays, R8G8B8A8,
/// B8G8R8A8, BC1 RGB and RGBA, BC2, BC3 and BC7.
const _srgbFormats = {43, 50, 132, 134, 136, 138, 146};

/// A draw's programs in merged form: programs that hold the code of many
/// draws' programs, told apart per draw by the header that its layer block
/// starts with, a uvec4 of [surface], [flags], 0 and 0.
class MergedForm {
  const MergedForm(
    this.vertex,
    this.pixel,
    this.surface,
    this.flags,
    this.vertexSamplers,
    this.pixelSamplers,
  );

  /// The merged programs' ids.
  final String vertex, pixel;

  /// The header's words: which of the merged code the draw runs and the
  /// switches it reads.
  final int surface, flags;

  /// The draw's own sampler slot by the merged program's, per stage.
  final Map<int, int> vertexSamplers, pixelSamplers;
}
