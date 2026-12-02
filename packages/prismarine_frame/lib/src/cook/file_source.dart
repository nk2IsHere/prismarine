import 'dart:io';
import 'dart:typed_data';

/// The files of one folder by their paths in it, with `/` between the parts.
/// An application gives its own source to read cooked data from a store
/// other than a folder on disk, such as an archive. A missing folder has no
/// files and no folders.
abstract interface class FileSource {
  /// The text that identifies the source in messages, the folder's path for
  /// a folder on disk.
  String get label;

  /// Returns true when the file [rel] exists.
  bool exists(String rel);

  /// Reads the file [rel] whole. Throws when it does not exist.
  Uint8List read(String rel);

  /// Reads the file [rel] whole, off this isolate's thread where the source
  /// can.
  Future<Uint8List> readAsync(String rel);

  /// Returns a function that reads the file [rel] whole. The function may
  /// be sent to another isolate of the process.
  Uint8List Function() reader(String rel);

  /// The names of the folders in the folder [rel], '' for the root.
  List<String> folders(String rel);

  /// The paths of the files below the folder [rel], relative to it.
  List<String> files(String rel);

  /// The source of the folder [rel].
  FileSource at(String rel);
}

/// The files of the folder [path] on disk. The folders and files are listed
/// in the order of the file system.
final class FolderSource implements FileSource {
  const FolderSource(this.path);

  final String path;

  @override
  String get label => path;

  String _p(String rel) => rel.isEmpty ? path : '$path/$rel';

  @override
  bool exists(String rel) => File(_p(rel)).existsSync();

  @override
  Uint8List read(String rel) => File(_p(rel)).readAsBytesSync();

  @override
  Future<Uint8List> readAsync(String rel) => File(_p(rel)).readAsBytes();

  @override
  Uint8List Function() reader(String rel) {
    final p = _p(rel);
    return () => File(p).readAsBytesSync();
  }

  @override
  List<String> folders(String rel) {
    final d = Directory(_p(rel));
    if (!d.existsSync()) return const [];
    return [
      // By the segments of the URI, since Windows lists with backslashes.
      for (final e in d.listSync().whereType<Directory>())
        e.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ];
  }

  @override
  List<String> files(String rel) {
    final d = Directory(_p(rel));
    if (!d.existsSync()) return const [];
    final from = d.uri.path.length;
    return [
      for (final e in d.listSync(recursive: true).whereType<File>())
        Uri.decodeComponent(e.uri.path.substring(from)),
    ];
  }

  @override
  FolderSource at(String rel) => FolderSource(_p(rel));
}
