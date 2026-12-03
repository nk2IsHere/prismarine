import 'dart:io';

import 'package:prismarine_cargo/prismarine_cargo.dart'
    show VisualStudio, cmakeHasGenerator;
import 'package:prismarine_cook/prismarine_cook.dart';

import 'engine_fetch.dart';
import 'toolchain.dart';

/// The result of one check of `prismarine doctor`.
class Finding {
  Finding.ok(this.what, this.detail) : problem = false, fix = null;
  Finding.problem(this.what, this.detail, this.fix) : problem = true;

  /// The thing checked, such as `Flutter` or `CMake`.
  final String what;

  /// The version or place found, or the cause of the problem.
  final String detail;
  final bool problem;

  /// The command or action that fixes a problem.
  final String? fix;
}

/// Runs a command and returns its output, or null when it cannot start or
/// fails.
typedef Reader = String? Function(List<String> command);

/// Checks the tools on this computer that prismarine needs. [os] is `macos`,
/// `linux` or `windows`. [flutterWant] is the Flutter version of the app, the
/// one of this command by default.
class ToolchainChecks {
  ToolchainChecks(
    this.toolchain,
    this.read, {
    required this.os,
    required this.env,
    String? flutterWant,
    bool Function(String path)? exists,
  }) : flutterWant = flutterWant ?? flutterVersion,
       exists = exists ?? ((p) => File(p).existsSync());

  final String flutterWant;

  final Toolchain toolchain;
  final Reader read;
  final String os;
  final Map<String, String> env;
  final bool Function(String path) exists;

  /// Runs every check of the toolchain. [release] is the engine release of the
  /// app, or null when none is known.
  List<Finding> all(EngineRelease? release) => [
    flutter(release),
    git(),
    ...rust(),
    if (os == 'macos') ...xcode(),
    if (os == 'linux') ...linuxPackages(),
    if (os == 'windows') visualStudio(),
    cmake(),
  ];

  Finding flutter(EngineRelease? release) {
    final root = toolchain.flutterRoot;
    if (root == null) {
      return Finding.problem(
        'Flutter',
        'no Flutter SDK in PRISMARINE_FLUTTER, ~/.prismarine/flutter or on PATH',
        Toolchain.installCommand(env),
      );
    }
    final v = toolchain.version;
    if (v != flutterWant) {
      return Finding.problem(
        'Flutter',
        'the SDK in $root is ${v ?? 'of an unknown version'}, but the app needs $flutterWant',
        'git -C "$root" fetch --tags && git -C "$root" checkout $flutterWant',
      );
    }
    if (os == 'windows' && root.contains(' ')) {
      return Finding.problem(
        'Flutter',
        'the SDK in $root has a space in its path, and Flutter does not build '
            'the native assets of an app or a test from there',
        r'move the SDK to a folder without a space, such as C:\flutter, and '
            'set PRISMARINE_FLUTTER to that folder',
      );
    }
    final rev = toolchain.engineRevision;
    if (release != null && rev != null && !rev.startsWith(release.revision)) {
      return Finding.problem(
        'Flutter',
        'the SDK in $root has engine $rev, but the release ${release.tag} needs engine ${release.revision}',
        'git -C "$root" checkout $flutterWant',
      );
    }
    return Finding.ok('Flutter', '$v in $root');
  }

  /// Checks the first `flutter.bat` on [path], the `PATH` of the shell, on
  /// Windows. A `flutter test` or `flutter build` started from a folder with
  /// a space in its path fails to build native assets. Null on other
  /// platforms.
  Finding? flutterOnPath(String path) {
    if (os != 'windows') return null;
    final dir = path
        .split(';')
        .where((d) => d.isNotEmpty)
        .firstWhere((d) => exists('$d\\flutter.bat'), orElse: () => '');
    if (dir.isEmpty) return Finding.ok('flutter on PATH', 'none');
    if (!dir.contains(' ')) return Finding.ok('flutter on PATH', 'in $dir');
    final root = toolchain.flutterRoot;
    return Finding.problem(
      'flutter on PATH',
      'the flutter in $dir has a space in its path, and `flutter test` or '
          '`flutter build` started from it fails to build native assets',
      root == null || root.contains(' ')
          ? r'move the SDK to a folder without a space, such as C:\flutter'
          : 'put $root\\bin first on PATH in place of $dir, or start Flutter '
                'as prismarine flutter <arguments>',
    );
  }

  Finding git() => read(['git', '--version']) == null
      ? Finding.problem('git', 'no git on PATH', switch (os) {
          'macos' => 'xcode-select --install',
          'linux' => 'sudo apt install git',
          _ => 'winget install Git.Git',
        })
      : Finding.ok(
          'git',
          read(['git', '--version'])!.replaceFirst('git version ', ''),
        );

  String? get _home {
    try {
      return homeDir(env);
    } on StateError {
      return null;
    }
  }

  /// The cargo on `PATH` or in `~/.cargo/bin`, or null.
  String? get cargo {
    if (read(['cargo', '--version']) != null) return 'cargo';
    try {
      final c =
          '${homeDir(env)}/.cargo/bin/cargo${os == 'windows' ? '.exe' : ''}';
      return exists(c) ? c : null;
    } on StateError {
      return null;
    }
  }

  List<Finding> rust() {
    final c = cargo;
    if (c == null) {
      return [
        Finding.problem(
          'Rust',
          'no cargo on PATH or in ~/.cargo/bin',
          os == 'windows'
              ? 'run rustup-init.exe from https://rustup.rs with its MSVC toolchain'
              : "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh",
        ),
      ];
    }
    final version = read([c, '--version']) ?? 'cargo';
    final home = _home;
    final rustupHome = env['RUSTUP_HOME'];
    if (home != null &&
        rustupHome != null &&
        rustupHome.isNotEmpty &&
        !exists('$home/.rustup/settings.toml')) {
      return [
        Finding.problem(
          'Rust',
          'rustup is in RUSTUP_HOME=$rustupHome. Build hooks do not receive that variable',
          os == 'windows'
              ? 'mklink /J "$home\\.rustup" "$rustupHome"'
              : 'ln -s "$rustupHome" ~/.rustup',
        ),
      ];
    }
    final rustup = c == 'cargo'
        ? 'rustup'
        : c.replaceFirst(RegExp(r'cargo(\.exe)?$'), 'rustup');
    final installed = read([rustup, 'target', 'list', '--installed']);
    final need = switch (os) {
      'macos' => ['aarch64-apple-darwin', 'x86_64-apple-darwin'],
      'windows' => [
        env['PROCESSOR_ARCHITECTURE'] == 'ARM64'
            ? 'aarch64-pc-windows-msvc'
            : 'x86_64-pc-windows-msvc',
      ],
      _ => <String>[],
    };
    final rust = Finding.ok('Rust', version.replaceFirst('cargo ', ''));
    if (installed == null || need.isEmpty) return [rust];
    final have = installed.split(RegExp(r'\s+')).toSet();
    final missing = need.where((t) => !have.contains(t)).toList();
    return [
      rust,
      if (missing.isEmpty)
        Finding.ok('Rust targets', need.join(', '))
      else
        Finding.problem(
          'Rust targets',
          'missing ${missing.join(', ')}',
          'rustup target add ${missing.join(' ')}',
        ),
    ];
  }

  Finding cmake() {
    if (os == 'windows') return _windowsCmake();
    final v = read(['cmake', '--version']);
    if (v != null) {
      return Finding.ok(
        'CMake',
        v.split('\n').first.replaceFirst('cmake version ', ''),
      );
    }
    return Finding.problem('CMake', 'no cmake on PATH', switch (os) {
      'macos' => 'brew install cmake',
      _ => 'sudo apt install cmake',
    });
  }

  /// Checks the CMake that build hooks use on Windows, the CMake of the
  /// newest Visual Studio or else the one on `PATH`, against the generator of
  /// that Visual Studio.
  Finding _windowsCmake() {
    final vs = _visualStudio;
    if (vs == null) {
      return Finding.problem(
        'CMake',
        'no Visual Studio with its C++ tools, which provides CMake',
        _vsFix,
      );
    }
    final generator = vs.generator;
    if (generator == null) {
      return Finding.problem(
        'CMake',
        'prismarine knows no CMake generator for Visual Studio ${vs.version} in ${vs.root}',
        'install Visual Studio 2022 or 2026 with the workload "Desktop development with C++"',
      );
    }
    final cmake = exists(vs.cmake) ? vs.cmake : 'cmake';
    final help = read([cmake, '--help']);
    if (help == null) {
      return Finding.problem(
        'CMake',
        'no CMake in ${vs.root} and none on PATH',
        'add the component "C++ CMake tools for Windows" to ${vs.root} in the Visual Studio Installer',
      );
    }
    if (!cmakeHasGenerator(help, generator)) {
      return Finding.problem(
        'CMake',
        'the CMake at $cmake has no generator "$generator" for ${vs.root}',
        'add the component "C++ CMake tools for Windows" to ${vs.root} in the Visual Studio Installer',
      );
    }
    return Finding.ok('CMake', '$cmake with "$generator"');
  }

  List<Finding> xcode() {
    final v = read(['xcodebuild', '-version']);
    if (v == null) {
      final selected = read(['xcode-select', '-p']) ?? '';
      return [
        if (selected.contains('CommandLineTools'))
          Finding.problem(
            'Xcode',
            'the command-line tools are selected in place of Xcode',
            'sudo xcode-select -s /Applications/Xcode.app',
          )
        else
          Finding.problem(
            'Xcode',
            'no Xcode',
            'install Xcode from the App Store, then sudo xcode-select -s /Applications/Xcode.app',
          ),
      ];
    }
    final metal = read(['xcrun', '-sdk', 'macosx', '-f', 'metal']);
    return [
      Finding.ok('Xcode', v.split('\n').first.replaceFirst('Xcode ', '')),
      if (metal == null)
        Finding.problem(
          'Metal compiler',
          'Xcode has no Metal toolchain. Without it the shaders compile at run time',
          'xcodebuild -downloadComponent MetalToolchain',
        )
      else
        Finding.ok('Metal compiler', metal),
    ];
  }

  List<Finding> linuxPackages() {
    const tools = {
      'clang++': 'clang',
      'ninja': 'ninja-build',
      'pkg-config': 'pkg-config',
      'xz': 'xz-utils',
    };
    const libs = {
      'gtk+-3.0': 'libgtk-3-dev',
      'alsa': 'libasound2-dev',
      'liblzma': 'liblzma-dev',
    };
    final missing = <String>[];
    for (final MapEntry(:key, :value) in tools.entries) {
      if (read([key, '--version']) == null) missing.add(value);
    }
    final pkg = read(['pkg-config', '--version']) != null;
    for (final MapEntry(:key, :value) in libs.entries) {
      if (!pkg || read(['pkg-config', '--exists', key]) == null) {
        missing.add(value);
      }
    }
    if (missing.isEmpty) {
      return [
        Finding.ok('Linux packages', 'build tools, GTK 3, ALSA and LZMA'),
      ];
    }
    return [
      Finding.problem(
        'Linux packages',
        'missing ${missing.join(', ')}',
        'sudo apt install ${missing.join(' ')}',
      ),
    ];
  }

  VisualStudio? get _visualStudio =>
      VisualStudio.find((c) => read(c), env, exists: exists);

  static const _vsFix =
      'install the workload "Desktop development with C++" of Visual Studio 2022';

  Finding visualStudio() {
    final vs = _visualStudio;
    if (vs == null) {
      return Finding.problem(
        'Visual Studio',
        'no Visual Studio 2022 with its C++ tools',
        _vsFix,
      );
    }
    return Finding.ok('Visual Studio', '${vs.version} in ${vs.root}');
  }
}

/// Checks the engine of [release] that [search] found against [toolchain].
/// [read] runs the tools and [env] holds the settings of the engine folder.
List<Finding> engineChecks(
  EngineRelease release,
  EngineSearch search,
  Toolchain toolchain,
  Reader read,
  Map<String, String> env,
) {
  final e = search.engine;
  if (e == null) {
    final other = search.otherRelease == null
        ? ''
        : ', only ${search.otherRelease}';
    return [
      Finding.problem(
        'Engine',
        'no engine ${release.name} for ${search.target} in ${search.dir}$other',
        'prismarine engine',
      ),
      ...downloadChecks(release, read, env),
    ];
  }
  final missing = e.missingParts;
  if (missing.isNotEmpty) {
    return [
      Finding.problem(
        'Engine',
        'the engine in ${e.outPath} lacks ${missing.join(', ')}',
        e.fetched ? 'prismarine engine --force' : 'prismarine engine build',
      ),
    ];
  }
  final out = <Finding>[
    Finding.ok(
      'Engine',
      e.fetched
          ? '${release.name} in ${search.dir}/${search.target}'
          : 'built from the patches in ${e.src}, not checked against the patches of ${release.name}',
    ),
  ];
  final rev = toolchain.engineRevision;
  if (e.revision != null && rev != null && e.revision != rev) {
    out.add(
      Finding.problem(
        'Engine and SDK',
        'the engine is for Flutter engine ${e.revision}, but the SDK has $rev',
        'git -C "${toolchain.flutterRoot}" checkout $flutterVersion',
      ),
    );
  }
  return out;
}

/// Checks that the engine of [release] can be downloaded. gh must be on the
/// `PATH` of [read] and logged in, and [env] must give the repository of the
/// releases.
List<Finding> downloadChecks(
  EngineRelease release,
  Reader read,
  Map<String, String> env,
) {
  final archive = env['PRISMARINE_ENGINE_ARCHIVE'];
  if (archive != null && archive.isNotEmpty) {
    return [Finding.ok('Engine download', 'from the archive $archive')];
  }
  final out = <Finding>[];
  if (read(['gh', '--version']) == null) {
    out.add(
      Finding.problem(
        'GitHub CLI',
        'no gh on PATH. The engine download needs it',
        Platform.isMacOS
            ? 'brew install gh'
            : Platform.isWindows
            ? 'winget install GitHub.cli'
            : 'sudo apt install gh',
      ),
    );
  } else if ((env['GH_TOKEN'] ?? '').isEmpty &&
      read(['gh', 'auth', 'status']) == null) {
    out.add(
      Finding.problem(
        'GitHub CLI',
        'gh is not logged in and GH_TOKEN is not set',
        'gh auth login',
      ),
    );
  } else {
    out.add(Finding.ok('GitHub CLI', 'logged in'));
  }
  final repo = releaseRepository(release, env);
  out.add(
    repo == null
        ? Finding.problem(
            'Release repository',
            'PRISMARINE_ENGINE_REPO is not set',
            repoFix,
          )
        : Finding.ok('Release repository', repo),
  );
  return out;
}

/// The command that sets the repository of the engine releases in the shell
/// of this OS.
String get repoFix => Platform.isWindows
    ? r'$env:PRISMARINE_ENGINE_REPO = "<owner>/<name>" of the engine releases'
    : 'export PRISMARINE_ENGINE_REPO=<owner>/<name> of the engine releases';
