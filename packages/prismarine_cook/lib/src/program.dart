import 'dart:io';

/// Returns [program], the first word of an asset step's command, as a path
/// that the platform starts.
///
/// A program without a folder in it, such as `dart`, is found on `PATH` and
/// is returned as it is. A relative program with a folder in it, such as
/// `build/tool/bin/tool`, is in [appDir]. On Windows every `/` becomes `\`
/// and a program without an extension gets `.exe` when that file exists.
/// [windows] and [exists] default to the running platform and the file
/// system.
String resolveProgram(
  String program, {
  required String appDir,
  bool? windows,
  bool Function(String path)? exists,
}) {
  final win = windows ?? Platform.isWindows;
  final hasFolder = program.contains('/') || (win && program.contains(r'\'));
  if (!hasFolder) return program;
  var path = _isAbsolute(program, win) ? program : '$appDir/$program';
  if (!win) return path;
  path = path.replaceAll('/', r'\');
  final name = path.substring(path.lastIndexOf(r'\') + 1);
  if (!name.contains('.') &&
      (exists ?? (p) => File(p).existsSync())('$path.exe')) {
    path = '$path.exe';
  }
  return path;
}

/// Returns [command] with its program resolved by [resolveProgram].
List<String> resolveCommand(
  List<String> command, {
  required String appDir,
  bool? windows,
  bool Function(String path)? exists,
}) => [
  resolveProgram(
    command.first,
    appDir: appDir,
    windows: windows,
    exists: exists,
  ),
  ...command.skip(1),
];

bool _isAbsolute(String path, bool windows) {
  if (!windows) return path.startsWith('/');
  // `C:\x`, `C:/x`, `\\server\share` and a path from the root of the drive.
  return path.startsWith('/') ||
      path.startsWith(r'\') ||
      RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);
}
