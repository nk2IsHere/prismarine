import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The compiled form of one entry text. It holds a bundle with this one
/// shader for every backend, compiled with the file name [stem], with the
/// final source of the entry.
class CompiledEntry {
  const CompiledEntry(this.stem, this.bundle, this.source);

  /// The file name without its extension at the compile of the entry.
  final String stem;

  /// The impellerc bundle of the one shader, uncompressed.
  final Uint8List bundle;

  /// The source after the blocks that the compiler dropped became structs.
  final String source;
}

/// Compiled shader entries and Metal libraries, kept by the inputs of their
/// compile.
///
/// The key of an entry covers its text with every included file, its bundle
/// spec without the file, the compile settings and the identity of impellerc
/// and of the Metal compiler, which is their path, size and time. The key
/// leaves out the entry's file name where only the length of the name
/// reaches the compiled code (see [shape]). Entries of the same text then
/// compile once. A Metal library is kept by the Metal source it was compiled
/// from.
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
      // The version of the cached contents. A change to the processing of an
      // entry raises it.
      'v2\n${identity(impellerc)}\n${identity(metal)}\n${jsonEncode(settings)}',
    );
  }

  final String dir;
  final String _tools;
  final _texts = <String, String?>{};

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
  String key(Object? spec, String shape, String file, String includeRoot) {
    final b = StringBuffer(_tools)
      ..write('\nentry ')
      ..write(shape)
      ..write(' ')
      ..write(jsonEncode(spec));
    final seen = <String>{};
    void add(String path, bool included) {
      if (!seen.add(path)) return;
      final text = included
          ? _texts.putIfAbsent(path, () => _read(path))
          : _read(path);
      if (text == null) {
        b.write('\nmissing $path');
        return;
      }
      b
        ..write('\n')
        ..write(text.length)
        ..write('\n')
        ..write(text);
      for (final m in _include.allMatches(text)) {
        add('$includeRoot/${m[1]}', true);
      }
    }

    add(file, false);
    return sha256.convert(utf8.encode(b.toString())).toString();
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
      j['source']! as String,
    );
  }

  /// Keeps [entry] under [key]. The metadata is written last, which makes an
  /// entry whole or absent.
  void storeEntry(String key, CompiledEntry entry) {
    _write(_path('entries', key, 'shaderbundle.gz'), gzip.encode(entry.bundle));
    _write(
      _path('entries', key, 'json'),
      utf8.encode(jsonEncode({'stem': entry.stem, 'source': entry.source})),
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

final _letter = RegExp('[A-Za-z]');
final _include = RegExp(r'#include "([^"]+)"');

String? _read(String path) {
  final f = File(path);
  return f.existsSync() ? f.readAsStringSync() : null;
}
