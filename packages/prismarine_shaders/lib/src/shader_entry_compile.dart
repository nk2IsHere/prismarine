import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'impellerc_order.dart';
import 'metal_compile.dart';
import 'shader_bundle.dart';
import 'shader_bundle_cache.dart';
import 'shader_bundle_split.dart';

/// An entry text to compile. It has the id and source file of one entry of
/// the text, its stage and its [ShaderEntryCache.shape].
typedef EntryText = ({String id, String file, String stage, String? shape});

/// The result of [compileEntryTexts].
class EntryCompileReport {
  EntryCompileReport(this.failed, this.compiled, this.orderMismatches);

  /// The message of impellerc for each key that failed, with the entry id
  /// of its compile.
  final Map<String, (String, String)> failed;

  /// The count of keys compiled and kept.
  final int compiled;

  /// The impellerc runs whose order of shaders differs from
  /// [impellercBundleOrder].
  final int orderMismatches;
}

/// Compiles the entry text of each key of [texts] with [impellerc] in runs of
/// [batch] texts with [jobs] runs at a time. Keeps each text in [cache].
///
/// A text with a shape compiles as a copy of its source under the name
/// [ShaderEntryCache.stemFor] gives, in the folder of its source. A text
/// without one compiles under the name of its entry. [scratch] holds the
/// bundles of the runs.
///
/// The compiler runs in [includeRoot] and gets no `--include`. It searches
/// its working folder for includes first. On Windows it reads the bytes of an
/// `--include` in the system's code page and misses a folder whose name has
/// letters outside of ASCII.
Future<EntryCompileReport> compileEntryTexts(
  Map<String, EntryText> texts,
  ShaderBundleSettings settings, {
  required ShaderEntryCache cache,
  required String impellerc,
  required String includeRoot,
  required String scratch,
  int jobs = 4,
  int batch = shardEntries,
}) async {
  // A path in place of a name on PATH is relative to this process.
  final compiler = impellerc.contains(RegExp(r'[/\\]'))
      ? File(impellerc).absolute.path
      : impellerc;
  String absolute(String path) => File(path).absolute.path;
  final failed = <String, (String, String)>{};
  var compiled = 0, mismatches = 0;
  // The id and file that each key compiles under.
  final under = <String, (String, String)>{};
  for (final MapEntry(:key, value: t) in texts.entries) {
    if (t.shape == null) {
      under[key] = (t.id, t.file);
      continue;
    }
    final stem = ShaderEntryCache.stemFor(key, t.shape!);
    final dir = t.file.substring(0, t.file.lastIndexOf('/'));
    final effect = t.id.substring(0, t.id.indexOf('/'));
    under[key] = ('$effect/$stem.${t.stage}', '$dir/$stem.${t.stage}');
  }
  final keys = texts.keys.toList()
    ..sort((a, b) => texts[a]!.id.compareTo(texts[b]!.id));
  final runs = [
    for (var i = 0; i < keys.length; i += batch)
      keys.sublist(i, (i + batch).clamp(0, keys.length)),
  ];
  var next = 0;

  Future<String?> run(List<String> ks, String out) async {
    final spec = {
      for (final k in ks)
        under[k]!.$1: settings.entry(absolute(under[k]!.$2), texts[k]!.stage),
    };
    final r = await Process.run(compiler, [
      '--sl=${absolute(out)}',
      '--shader-bundle=${jsonEncode(spec)}',
      ...settings.impellercArgs,
    ], workingDirectory: includeRoot);
    if (r.exitCode == 0) return null;
    final msg = '${r.stdout}\n${r.stderr}'
        .split('\n')
        .where(
          (l) =>
              l.trim().isNotEmpty &&
              !l.startsWith('Frame ') &&
              !l.contains('backtrace'),
        )
        .take(3)
        .join(' | ');
    return msg.isEmpty ? 'impellerc exit ${r.exitCode}' : msg;
  }

  // Keeps the texts of [ks], which compiled together into [out]. The
  // sources lose the blocks that the compiler dropped and compile again.
  // The sources and the bundle then agree.
  Future<void> keep(List<String> ks, String out) async {
    final bytes = File(out).readAsBytesSync();
    final names = shaderBundleNames(bytes);
    final order = impellercBundleOrder([for (final k in ks) under[k]!.$1]);
    if (names.join('\n') != order.join('\n')) mismatches++;
    final byName = {for (final k in ks) under[k]!.$1: k};
    final singles = <String, Uint8List>{};
    final split = splitShaderBundle(bytes);
    for (var i = 0; i < names.length; i++) {
      singles[byName[names[i]]!] = split[i];
    }
    final bound = <String, List<String>?>{};
    final again = <String>[];
    for (final k in ks) {
      final text = File(under[k]!.$2).readAsStringSync();
      var kept = text;
      for (final msl in metalSources(singles[k]!).values) {
        bound[k] = metalBoundBlocks(msl);
        kept = unboundBlocksAsStructs(text, bound[k]!.toSet());
      }
      if (kept != text) {
        File(under[k]!.$2).writeAsStringSync(kept);
        again.add(k);
      }
    }
    if (again.isNotEmpty && await run(again, out) == null) {
      final b = File(out).readAsBytesSync();
      final split = splitShaderBundle(b);
      final names = shaderBundleNames(b);
      for (var i = 0; i < names.length; i++) {
        singles[byName[names[i]]!] = split[i];
      }
    }
    for (final k in ks) {
      final stem = under[k]!.$1.substring(under[k]!.$1.indexOf('/') + 1);
      cache.storeEntry(
        k,
        CompiledEntry(
          stem.substring(0, stem.length - texts[k]!.stage.length - 1),
          singles[k]!,
          bound[k],
        ),
      );
      compiled++;
    }
  }

  Future<void> worker(int w) async {
    final out = '$scratch/run$w.shaderbundle';
    while (next < runs.length) {
      final ks = runs[next++];
      for (final k in ks) {
        if (texts[k]!.shape != null) {
          File(
            under[k]!.$2,
          ).writeAsStringSync(File(texts[k]!.file).readAsStringSync());
        }
      }
      try {
        if (await run(ks, out) == null) {
          await keep(ks, out);
          continue;
        }
        // Finds the texts that fail and keeps the rest.
        for (final k in ks) {
          final msg = await run([k], out);
          if (msg == null) {
            await keep([k], out);
          } else {
            failed[k] = (msg, under[k]!.$1);
          }
        }
      } finally {
        for (final k in ks) {
          final f = File(under[k]!.$2);
          if (texts[k]!.shape != null && f.existsSync()) f.deleteSync();
        }
        final o = File(out);
        if (o.existsSync()) o.deleteSync();
      }
    }
  }

  await Future.wait([for (var j = 0; j < jobs; j++) worker(j)]);
  return EntryCompileReport(failed, compiled, mismatches);
}
