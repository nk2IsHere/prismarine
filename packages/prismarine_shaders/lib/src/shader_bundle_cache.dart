import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'source_hash.dart';

/// The compiled form of one entry text. It holds a bundle with this one
/// shader for every backend, compiled with the file name [stem], with the
/// uniform blocks that the compiled shader binds.
class CompiledEntry {
  const CompiledEntry(this.stem, this.bundle, this.bound);

  /// The file name without its extension at the compile of the entry.
  final String stem;

  /// The impellerc bundle of the one shader, uncompressed.
  final Uint8List bundle;

  /// The uniform blocks that the Metal source binds, or null without a Metal
  /// source. The other blocks of an entry's file become structs
  /// ([unboundBlocksAsStructs]).
  final List<String>? bound;
}

/// Compiled shader entries and Metal libraries, kept by the inputs of their
/// compile.
///
/// The key of an entry covers its text with every included file, its bundle
/// spec without the file, the compile settings, the code of the compile and
/// the identity of impellerc and of the Metal compiler, which is their path,
/// size and time. The key leaves out the entry's file name where only the
/// length of the name reaches the compiled code (see [shape]). Entries of the
/// same text then compile once. A Metal library is kept by the Metal source it
/// was compiled from.
class ShaderEntryCache {
  ShaderEntryCache._(this.dir, this._tools);

  /// Opens the cache in [dir] for the tools at [impellerc] and [metal].
  /// [metal] is null without a Metal compiler. The keys cover [settings]
  /// as JSON.
  static ShaderEntryCache open(
    String dir,
    String impellerc,
    String? metal,
    Object settings,
  ) {
    String identity(String? path) {
      if (path == null) return '-';
      final f = File(path);
      if (!f.existsSync()) return path;
      final s = f.statSync();
      return '$path ${s.size} ${s.modified.microsecondsSinceEpoch}';
    }

    return ShaderEntryCache._(
      dir,
      '$_entryCode\n${identity(impellerc)}\n${identity(metal)}\n'
      '${jsonEncode(settings)}',
    );
  }

  final String dir;
  final String _tools;
  final _texts = <String, String?>{};
  final _expanded = <String, String>{};

  /// Returns the shape of an entry file name [stem], a part of the cache's
  /// key. Returns null when the entry compiles with its own name only.
  ///
  /// impellerc names an entry's function after its file name, with the
  /// characters other than letters, digits and `_` left out and `i_` before
  /// a name that does not start with a letter [SRC impeller/compiler/
  /// utilities.cc ConvertToEntrypointName]. Two names with the same count of
  /// kept characters and the same kind of first character give functions of
  /// the same length. A name with `__` or shorter than 16 kept characters
  /// keeps its own entries.
  static String? shape(String stem) {
    final kept = stem.replaceAll(RegExp('[^A-Za-z0-9_]'), '');
    if (kept.length < 16 || kept.contains('__') || stem.startsWith('_')) {
      return null;
    }
    return '${_letter.hasMatch(stem[0]) ? 'a' : 'd'}${kept.length}';
  }

  /// Returns the function name that impellerc derives from [stem], without
  /// the stage and `_main`.
  static String functionName(String stem) =>
      '${_letter.hasMatch(stem[0]) ? '' : 'i_'}'
      '${stem.replaceAll(RegExp('[^A-Za-z0-9_]'), '')}';

  /// Returns the file name without extension that the entry of [key] and
  /// [shape] compiles under. It has only hexadecimal digits and the shape's
  /// length and kind of first character.
  static String stemFor(String key, String shape) {
    final n = int.parse(shape.substring(1));
    final hex = (key * (n ~/ key.length + 1)).substring(0, n);
    final first = shape[0] == 'a'
        ? 'abcdef'[int.parse(hex[0], radix: 16) % 6]
        : '${int.parse(hex[0], radix: 16) % 10}';
    return '$first${hex.substring(1)}';
  }

  /// Returns the key of an entry with [spec], its bundle spec without the
  /// file, and its source in [file]. [shape] is [shape] of the file name
  /// without extension, else that name itself. An `#include "<path>"`
  /// resolves against [includeRoot].
  ///
  /// The key covers the source with every include in place of its line and
  /// the uniform blocks that the file itself declares. Entries whose files
  /// include the same code from different paths share a key.
  String key(Object? spec, String shape, String file, String includeRoot) {
    final text = _read(file);
    final b = StringBuffer(_tools)
      ..write('\nentry ')
      ..write(shape)
      ..write(' ')
      ..write(jsonEncode(spec))
      ..write('\nblocks');
    if (text == null) {
      b.write('\nmissing $file');
    } else {
      for (final m in uniformBlock.allMatches(text)) {
        b
          ..write(' ')
          ..write(m[1]);
      }
      b
        ..write('\n')
        ..write(_expand(text, includeRoot, 0));
    }
    return sha256.convert(utf8.encode(b.toString())).toString();
  }

  String _expand(String text, String includeRoot, int depth) {
    if (depth > 32) return text;
    return text.replaceAllMapped(_include, (m) {
      final path = '$includeRoot/${m[1]}';
      final cached = _expanded[path];
      if (cached != null) return cached;
      final t = _texts.putIfAbsent(path, () => _read(path));
      return _expanded[path] = t == null
          ? 'missing ${m[1]}'
          : _expand(t, includeRoot, depth + 1);
    });
  }

  /// Whether the cache has an entry under [key].
  bool has(String key) => File(_path('entries', key, 'json')).existsSync();

  /// Returns the entry kept under [key], or null when the cache lacks it.
  CompiledEntry? entry(String key) {
    final meta = File(_path('entries', key, 'json'));
    if (!meta.existsSync()) return null;
    final j = jsonDecode(meta.readAsStringSync()) as Map<String, Object?>;
    return CompiledEntry(
      j['stem']! as String,
      Uint8List.fromList(
        gzip.decode(
          File(_path('entries', key, 'shaderbundle.gz')).readAsBytesSync(),
        ),
      ),
      (j['bound'] as List?)?.cast<String>(),
    );
  }

  /// Keeps [entry] under [key]. The metadata is written last, which makes an
  /// entry whole or absent.
  void storeEntry(String key, CompiledEntry entry) {
    _write(_path('entries', key, 'shaderbundle.gz'), gzip.encode(entry.bundle));
    _write(
      _path('entries', key, 'json'),
      utf8.encode(jsonEncode({'stem': entry.stem, 'bound': entry.bound})),
    );
  }

  /// Returns the key of the Metal library of [msl] with [flags].
  String metalKey(Uint8List msl, List<String> flags) => sha256.convert([
    ...utf8.encode('$_tools\n${flags.join(' ')}\n'),
    ...msl,
  ]).toString();

  /// Returns the Metal library or the compiler's error kept under [key], or
  /// null when the cache lacks both.
  (Uint8List?, String?)? metal(String key) {
    final lib = File(_path('metal', key, 'metallib'));
    if (lib.existsSync()) return (lib.readAsBytesSync(), null);
    final err = File(_path('metal', key, 'error'));
    if (err.existsSync()) return (null, err.readAsStringSync());
    return null;
  }

  /// Keeps the Metal library [lib] or the compiler's [error] under [key].
  void storeMetal(String key, Uint8List? lib, String? error) => lib != null
      ? _write(_path('metal', key, 'metallib'), lib)
      : _write(_path('metal', key, 'error'), utf8.encode(error ?? ''));

  String _path(String kind, String key, String ext) =>
      '$dir/$kind/${key.substring(0, 2)}/$key.$ext';

  void _write(String path, List<int> bytes) {
    final tmp = File('$path.$pid.tmp')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    tmp.renameSync(path);
  }
}

/// The hash of the sources that compile an entry and make its kept form. A
/// change to one of them compiles every entry again.
final _entryCode = dartSourceHash(const [
  'package:prismarine_shaders/src/metal_compile.dart',
  'package:prismarine_shaders/src/shader_bundle_cache.dart',
  'package:prismarine_shaders/src/shader_bundle_split.dart',
  'package:prismarine_shaders/src/shader_entry_compile.dart',
]);

final _letter = RegExp('[A-Za-z]');
final _include = RegExp(r'#include "([^"]+)"');

/// A uniform block declaration, `uniform Name { … } instance;`.
final uniformBlock = RegExp(r'uniform (\w+) \{([^}]*)\} (\w+);');

String? _read(String path) {
  final f = File(path);
  return f.existsSync() ? f.readAsStringSync() : null;
}
