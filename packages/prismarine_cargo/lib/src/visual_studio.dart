/// Runs a command and returns its output, or null when it cannot start or
/// fails.
typedef CommandReader = String? Function(List<String> command);

/// A Visual Studio with the C++ build tools, as vswhere reports it.
class VisualStudio {
  const VisualStudio(this.root, this.version);

  /// The installation folder, such as
  /// `C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools`.
  final String root;

  /// The installation version, such as `18.11.12402.416`.
  final String version;

  int? get major => int.tryParse(version.split('.').first);

  /// The CMake generator of this Visual Studio, such as
  /// `Visual Studio 18 2026`. Null for a major version that has no known
  /// generator. The year is not vswhere's product line version, which is
  /// `18` for Visual Studio 2026.
  String? get generator => switch (_years[major]) {
    final year? => 'Visual Studio $major $year',
    null => null,
  };

  /// The CMake that this Visual Studio bundles with its component "C++ CMake
  /// tools for Windows".
  String get cmake =>
      '$root\\Common7\\IDE\\CommonExtensions\\Microsoft\\CMake\\CMake\\bin\\cmake.exe';

  static const _years = {15: 2017, 16: 2019, 17: 2022, 18: 2026};

  /// Finds the newest Visual Studio with the C++ build tools through the
  /// vswhere of the installer in `ProgramFiles(x86)` of [environment].
  /// Returns null when there is none.
  static VisualStudio? find(
    CommandReader read,
    Map<String, String> environment, {
    required bool Function(String path) exists,
  }) {
    final pf = environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
    final vswhere = '$pf\\Microsoft Visual Studio\\Installer\\vswhere.exe';
    if (!exists(vswhere)) return null;
    String? query(String property) {
      final v = read([
        vswhere,
        '-latest',
        '-products',
        '*',
        '-requires',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
        '-property',
        property,
      ]);
      final line = v?.trim().split('\n').first.trim();
      return line == null || line.isEmpty ? null : line;
    }

    final root = query('installationPath');
    final version = query('installationVersion');
    if (root == null || version == null) return null;
    return VisualStudio(root, version);
  }
}

/// Returns true when [help], the output of `cmake --help`, lists
/// [generator] among its generators.
bool cmakeHasGenerator(String help, String generator) {
  for (final line in help.split('\n')) {
    var t = line.trim();
    if (t.startsWith('* ')) t = t.substring(2);
    final name = t.split('=').first.replaceFirst('[arch]', '').trim();
    if (name == generator) return true;
  }
  return false;
}
