import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'impellerc_order.dart';
import 'metal_compile.dart';
import 'shader_bundle_cache.dart';
import 'shader_bundle_split.dart';
import 'shader_entry_compile.dart';

/// The settings of a bundle build. [backends] maps each impellerc backend,
/// such as `metal_desktop` or `vulkan`, to the directory of its bundles.
/// [impellercArgs] go to every impellerc run. [entryOptions] go into every
/// bundle entry, such as `metal_preserve_invariance` or `spirv_optimize`.
class ShaderBundleSettings {
  const ShaderBundleSettings({
    required this.backends,
    this.impellercArgs = const [],
    this.entryOptions = const {},
  });

  final Map<String, String> backends;
  final List<String> impellercArgs;
  final Map<String, Object> entryOptions;

  /// One shader bundle entry for [stage] in [file]. [stage] is `vert`, `frag`
  /// or `comp`, or its long form `vertex`, `fragment` or `compute`.
  Map<String, Object> entry(String file, String stage) => {
    'type': switch (stage) {
      'vert' || 'vertex' => 'vertex',
      'comp' || 'compute' => 'compute',
      _ => 'fragment',
    },
    'file': file,
    'targets': backends.keys.toList(),
    ...entryOptions,
  };
}

/// Returns [glsl] with each uniform block that is not in [bound] turned into
/// a plain struct with an instance of the same name. Code that reads the
/// block still compiles and the shader asks for no binding that the
/// compiled shader lacks.
String unboundBlocksAsStructs(String glsl, Set<String> bound) =>
    glsl.replaceAllMapped(uniformBlock, (m) {
      if (bound.contains(m[1])) return m[0]!;
      return 'struct ${m[1]}_unbound {${m[2]}};\n${m[1]}_unbound ${m[3]};';
    });

/// Finds the impellerc of the patched engine. Returns `$PRISMARINE_IMPELLERC`,
/// else the newest `<root>/out/<build>/impellerc` of the [engineRoots].
/// Returns null when none exists.
String? findImpellerc({List<String> engineRoots = const []}) {
  final env = Platform.environment['PRISMARINE_IMPELLERC'];
  if (env != null && File(env).existsSync()) return env;
  File? best;
  for (final root in engineRoots) {
    final out = Directory('$root/out');
    if (!out.existsSync()) continue;
    for (final build in out.listSync().whereType<Directory>()) {
      final f = File('${build.path}/impellerc');
      if (f.existsSync() &&
          (best == null ||
              f.lastModifiedSync().isAfter(best.lastModifiedSync()))) {
        best = f;
      }
    }
  }
  return best?.path;
}

/// The default number of entries in a shard. A reader loads a whole shard for
/// any one of its shaders. A small shard keeps the bytes that one scene reads
/// low.
const shardEntries = 25;

/// The result of [buildShaderBundles].
class ShaderBundleReport {
  ShaderBundleReport(
    this.bundled,
    this.failed,
    this.bytes, {
    this.cached = 0,
    this.compiled = 0,
    this.metalCompiled = 0,
  });
  final int bundled;

  /// The entries of [bundled] whose compiled text came from the cache.
  final int cached;

  /// The distinct entry texts that impellerc compiled.
  final int compiled;

  /// The Metal libraries that the Metal compiler made.
  final int metalCompiled;

  /// The message of impellerc for each failed entry id.
  final Map<String, String> failed;

  /// The bytes on disk for each backend directory.
  final Map<String, int> bytes;
}

/// Builds the bundles of the program tree in [root] with [impellerc] and
/// [settings]. Each `<root>/programs/<effect>/<file>` outside a `bodies`
/// folder is one entry. Each effect is built in shards of [shard] entries
/// with [jobs] compiler runs at a time. A shard gives one gzip-compressed
/// bundle per backend at
/// `<root>/bundle/<directory>/<effect>.<k>.shaderbundle.gz` and its sources
/// move to `<root>/programs/<effect>/<k>/`. The failures go to
/// `<root>/build.log`. With [effects], only the shards of these effects are
/// built again. Entries of one text compile once ([ShaderEntryCache]). With
/// [cacheDir], the compiled texts and Metal libraries stay for later builds.
Future<ShaderBundleReport> buildShaderBundles(
  String root,
  ShaderBundleSettings settings, {
  required String impellerc,
  int jobs = 4,
  int shard = shardEntries,
  Set<String>? effects,
  String? cacheDir,
}) async {
  final tree = Directory('$root/programs');
  final entries =
      <String, (String, String)>{}; // entry id to its file and stage
  for (final f in tree.listSync(recursive: true).whereType<File>()) {
    // Windows lists with backslashes. Entry ids and effects use slashes.
    final rel = f.path.substring(tree.path.length + 1).replaceAll(r'\', '/');
    // Programs include the files of a bodies folder. They are not entries.
    if (rel.split('/').contains('bodies')) continue;
    if (effects != null && !effects.contains(rel.split('/').first)) continue;
    entries[rel] = (f.path.replaceAll(r'\', '/'), rel.split('.').last);
  }
  final out = Directory('$root/bundle');
  if (effects == null) {
    if (out.existsSync()) out.deleteSync(recursive: true);
  } else {
    // Deletes the bundles of these effects and keeps the rest.
    for (final f in out.listSync(recursive: true).whereType<File>()) {
      // A file has the form `<effect>.<k>.shaderbundle.gz` and the name of
      // an effect can contain a dot.
      final name = f.path.substring(f.parent.path.length + 1);
      final shardDot = name.lastIndexOf('.', name.indexOf('.shaderbundle') - 1);
      if (effects.contains(name.substring(0, shardDot))) f.deleteSync();
    }
  }
  for (final d in settings.backends.values) {
    Directory('${out.path}/$d').createSync(recursive: true);
  }
  final work = Directory('${out.path}/.work')..createSync(recursive: true);
  final byEffect = <String, List<String>>{};
  for (final e in entries.keys.toList()..sort()) {
    (byEffect[e.split('/').first] ??= []).add(e);
  }
  final groups = <(String, List<String>)>[
    for (final MapEntry(key: effect, value: all) in byEffect.entries)
      for (var i = 0; i < all.length; i += shard)
        (
          '$effect.${i ~/ shard}',
          all.sublist(i, (i + shard).clamp(0, all.length)),
        ),
  ];

  final metal = MetalCompiler.find();
  final flags = metalCompileFlags(settings.entryOptions);
  final cache = ShaderEntryCache.open(
    cacheDir ?? '${work.path}/cache',
    impellerc,
    metal?.metal,
    {
      'args': settings.impellercArgs,
      'options': '${settings.entryOptions}',
      'metalFlags': flags,
      'sdk': metal?.sdk,
    },
  );

  // The key of each entry and the texts that the cache lacks.
  final keyOf = <String, String>{};
  final stemOf = <String, String>{};
  final missing = <String, EntryText>{};
  for (final MapEntry(key: e, value: (file, stage)) in entries.entries) {
    final name = e.substring(e.lastIndexOf('/') + 1);
    final stem = stemOf[e] = name.substring(0, name.length - stage.length - 1);
    final shape = ShaderEntryCache.shape(stem);
    final spec = {...settings.entry(file, stage)}..remove('file');
    final key = keyOf[e] = cache.key(
      spec,
      shape ?? 'stem $stem',
      file,
      tree.path,
    );
    if (!missing.containsKey(key) && !cache.has(key)) {
      missing[key] = (id: e, file: file, stage: stage, shape: shape);
    }
  }
  final compile = await compileEntryTexts(
    missing,
    settings,
    cache: cache,
    impellerc: impellerc,
    includeRoot: tree.path,
    scratch: work.path,
    jobs: jobs,
  );

  final failed = <String, String>{};
  final metalErrors = <String, String>{};
  var bundled = 0, cached = 0, metalCompiled = 0, next = 0;

  Future<void> worker(int w) async {
    while (next < groups.length) {
      final (k, ids) = groups[next++];
      final good = <String>[];
      for (final e in ids) {
        if (compile.failed[keyOf[e]] case (final msg, final id)?) {
          final under = id.substring(id.indexOf('/') + 1);
          failed[e] = msg.replaceAll(under, e.substring(e.indexOf('/') + 1));
          File(entries[e]!.$1).deleteSync();
        } else {
          good.add(e);
          if (!missing.containsKey(keyOf[e])) cached++;
        }
      }
      if (good.isEmpty) continue;
      final items = <(Uint8List, String)>[];
      final libs = <String, Uint8List>{};
      for (final e in impellercBundleOrder(good)) {
        final entry = cache.entry(keyOf[e]!)!;
        final bytes = replaceBytes(
          entry.bundle,
          ShaderEntryCache.functionName(entry.stem),
          ShaderEntryCache.functionName(stemOf[e]!),
        );
        // The file loses the blocks that the compiler dropped. The source
        // and the bundle then agree.
        if (entry.bound case final bound?) {
          final src = File(entries[e]!.$1);
          final text = src.readAsStringSync();
          final kept = unboundBlocksAsStructs(text, bound.toSet());
          if (kept != text) src.writeAsStringSync(kept);
        }
        // Compiles the MSL of each entry ahead of time. The engine then
        // loads a library and compiles no source at run time. An entry that
        // the Metal compiler refuses keeps only its source and the compile
        // of the engine at run time reports the error.
        if (metal != null) {
          for (final msl in metalSources(bytes).values) {
            final mk = cache.metalKey(msl, flags);
            var hit = cache.metal(mk);
            if (hit == null) {
              hit = await metal.compile(msl, '${work.path}/metal$w', flags);
              cache.storeMetal(mk, hit.$1, hit.$2);
              metalCompiled++;
            }
            if (hit.$1 != null) libs[e] = hit.$1!;
            if (hit.$2 != null) metalErrors[e] = hit.$2!;
          }
        }
        items.add((bytes, e));
      }
      for (final MapEntry(key: backend, value: d)
          in settings.backends.entries) {
        final one = assembleShaderBundle(items, {
          backend,
        }, metalCompiled: backend == 'metal_desktop' ? libs : const {});
        // The gzip header's OS byte set to unknown (RFC 1952): dart:io writes
        // the host's, and a bundle made on Linux or macOS must be one file.
        final z = Uint8List.fromList(gzip.encode(one))..[9] = 255;
        File('${out.path}/$d/$k.shaderbundle.gz').writeAsBytesSync(z);
      }
      // Moves the sources into the folder of their shard.
      final shardDir = k.substring(k.lastIndexOf('.') + 1);
      for (final e in good) {
        final effect = e.substring(0, e.indexOf('/'));
        final name = e.substring(e.indexOf('/') + 1);
        final to = File('${tree.path}/$effect/$shardDir/$name')
          ..parent.createSync(recursive: true);
        File(entries[e]!.$1).renameSync(to.path);
      }
      bundled += good.length;
    }
  }

  await Future.wait([for (var j = 0; j < jobs; j++) worker(j)]);
  work.deleteSync(recursive: true);
  final bytes = {
    for (final d in settings.backends.values)
      d: Directory(
        '${out.path}/$d',
      ).listSync().whereType<File>().fold(0, (s, f) => s + f.lengthSync()),
  };
  File('$root/build.log').writeAsStringSync(
    [
      'impellerc $impellerc; ${entries.length} entries, $bundled bundled, '
          '${failed.length} failed, Metal compiled: ${metal != null}',
      if (compile.orderMismatches > 0)
        'order: ${compile.orderMismatches} impellerc runs ordered their '
            'shaders unlike libc++; the bundles keep libc++\'s order',
      for (final MapEntry(:key, :value) in failed.entries)
        'failed $key: $value',
      for (final MapEntry(:key, :value) in metalErrors.entries)
        'metal $key: $value',
    ].join('\n'),
  );
  return ShaderBundleReport(
    bundled,
    failed,
    bytes,
    cached: cached,
    compiled: compile.compiled,
    metalCompiled: metalCompiled,
  );
}

/// Returns [bytes] with each occurrence of [from] replaced by [to], which has
/// the same length.
Uint8List replaceBytes(Uint8List bytes, String from, String to) {
  if (from == to) return bytes;
  final f = utf8.encode(from), t = utf8.encode(to);
  assert(f.length == t.length);
  for (var i = 0; i + f.length <= bytes.length; i++) {
    if (bytes[i] != f[0]) continue;
    var j = 1;
    while (j < f.length && bytes[i + j] == f[j]) {
      j++;
    }
    if (j == f.length) {
      bytes.setRange(i, i + f.length, t);
      i += f.length - 1;
    }
  }
  return bytes;
}
