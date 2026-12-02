import 'dart:isolate';
import 'dart:typed_data';

import 'package:prismarine_archive/prismarine_archive.dart';
import 'package:prismarine_frame/prismarine_frame.dart';

/// The files of the folder [prefix] of an open zip archive. Paths compare
/// without case. The folders and files are listed in the archive's order.
final class ArchiveSource implements FileSource {
  /// The files of the whole of [archive].
  ArchiveSource(Archive archive) : this._(_Names(archive), '');

  ArchiveSource._(this._names, this.prefix);

  final _Names _names;

  /// The folder of the archive, '' for the whole archive.
  final String prefix;

  Archive get archive => _names.archive;

  @override
  String get label => prefix.isEmpty ? archive.path : '${archive.path}:$prefix';

  String _p(String rel) => prefix.isEmpty
      ? rel
      : rel.isEmpty
      ? prefix
      : '$prefix/$rel';

  int _entry(String rel) =>
      archive.find(_p(rel)) ??
      (throw ArchiveException('no entry ${_p(rel)} in ${archive.path}'));

  @override
  bool exists(String rel) => archive.find(_p(rel)) != null;

  @override
  Uint8List read(String rel) => archive.read(_entry(rel));

  @override
  Future<Uint8List> readAsync(String rel) =>
      Isolate.run(reader(rel), debugName: 'archive read');

  // The bytes of an archive's read are freed when the reading isolate ends:
  // the reader copies them into the Dart heap.
  @override
  Uint8List Function() reader(String rel) {
    final path = archive.path, handle = archive.handle, i = _entry(rel);
    return () => Uint8List.fromList(Archive.ofHandle(path, handle).read(i));
  }

  @override
  List<String> folders(String rel) => [
    for (final f in _names.folders[_names.key(_p(rel))] ?? const <String>[])
      f.substring(f.lastIndexOf('/') + 1),
  ];

  @override
  List<String> files(String rel) {
    final from = _p(rel);
    final cut = from.isEmpty ? 0 : from.length + 1;
    final out = <String>[];
    void walk(String key) {
      for (final f in _names.files[key] ?? const <String>[]) {
        out.add(f.substring(cut));
      }
      for (final d in _names.folders[key] ?? const <String>[]) {
        walk(d.toLowerCase());
      }
    }

    walk(_names.key(from));
    return out;
  }

  @override
  ArchiveSource at(String rel) => ArchiveSource._(_names, _p(rel));
}

/// Each folder's files and subfolders of an archive as their paths in it,
/// by the folder's lower-cased path, the root ''. Read on the first listing.
final class _Names {
  _Names(this.archive);

  final Archive archive;
  final files = <String, List<String>>{};
  final folders = <String, List<String>>{};
  var _read = false;

  String key(String rel) {
    if (!_read) _readNames();
    final r = rel.endsWith('/') ? rel.substring(0, rel.length - 1) : rel;
    return r.toLowerCase();
  }

  void _readNames() {
    _read = true;
    final seen = <String>{};
    for (final name in archive.names()) {
      if (name.endsWith('/')) continue;
      final cut = name.lastIndexOf('/');
      var folder = cut < 0 ? '' : name.substring(0, cut);
      (files[folder.toLowerCase()] ??= []).add(name);
      while (folder.isNotEmpty && seen.add(folder.toLowerCase())) {
        final up = folder.lastIndexOf('/');
        final above = up < 0 ? '' : folder.substring(0, up);
        (folders[above.toLowerCase()] ??= []).add(folder);
        folder = above;
      }
    }
  }
}
