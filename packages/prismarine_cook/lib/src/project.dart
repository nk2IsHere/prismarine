import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

import 'host.dart';

/// A prismarine app with its `prismarine.yaml`.
class Project {
  Project._(
    this.dir,
    this.name,
    this.engine,
    this.flutter,
    this.shaders,
    this.assets,
  );

  /// The folder of the app, which holds `pubspec.yaml` and `prismarine.yaml`.
  final String dir;

  /// The name of the package of the app.
  final String name;

  /// The engine release that the app builds and runs on, such as
  /// `engine-deb287481e3c-prismarine1`, or null when the file sets none.
  final String? engine;

  /// The version of the Flutter SDK that the app needs, such as `3.47.7`, or
  /// null when the file sets none.
  final String? flutter;
  final List<ShaderEntry> shaders;
  final List<AssetStep> assets;

  /// Reads the app in [dir]. Returns null when [dir] has no
  /// `prismarine.yaml`. Throws a [ProjectError] for a file that does not
  /// follow the form.
  static Project? load(String dir) {
    final file = File('$dir/prismarine.yaml');
    if (!file.existsSync()) return null;
    final pubspec = File('$dir/pubspec.yaml');
    final name = pubspec.existsSync()
        ? (loadYaml(pubspec.readAsStringSync()) as Map)['name'] as String? ?? ''
        : '';
    final Object? doc;
    try {
      doc = loadYaml(file.readAsStringSync());
    } on YamlException catch (e) {
      throw ProjectError('${file.path}: ${e.message}');
    }
    if (doc != null && doc is! Map) {
      throw ProjectError('${file.path}: the file is not a map.');
    }
    final map = (doc as Map?) ?? const {};
    for (final k in map.keys) {
      if (!const ['engine', 'flutter', 'shaders', 'assets'].contains(k)) {
        throw ProjectError(
          '${file.path}: unknown key "$k". The keys are engine, flutter, shaders and assets.',
        );
      }
    }
    String? value(String key, RegExp form, String example) {
      final v = map[key];
      if (v == null) return null;
      if (v is! String || !form.hasMatch(v)) {
        throw ProjectError(
          '${file.path}: $key must have the form of $example, not "$v".',
        );
      }
      return v;
    }

    Map<String, Map> section(String key) {
      final s = map[key];
      if (s == null) return const {};
      if (s is! Map) throw ProjectError('${file.path}: $key is not a map.');
      return {
        for (final MapEntry(:key, :value) in s.entries)
          if (value is Map)
            '$key': value
          else
            '$key': throw ProjectError('${file.path}: ${'$key'} is not a map.'),
      };
    }

    return Project._(
      dir,
      name,
      value(
        'engine',
        RegExp(r'^engine-[0-9a-f]{12}-[a-z][a-z0-9]*$'),
        'engine-deb287481e3c-prismarine1',
      ),
      value('flutter', RegExp(r'^\d+\.\d+\.\d+$'), '3.47.7'),
      [
        for (final MapEntry(:key, :value) in section('shaders').entries)
          ShaderEntry._parse(key, value, file.path),
      ],
      [
        for (final MapEntry(:key, :value) in section('assets').entries)
          AssetStep._parse(key, value, file.path),
      ],
    );
  }

  /// Finds the app of [start], the nearest folder at or above it with a
  /// `prismarine.yaml`. Returns null when none has one.
  static String? find(String start) {
    var d = Directory(start).absolute;
    while (true) {
      if (File('${d.path}/prismarine.yaml').existsSync()) return d.path;
      final up = d.parent;
      if (up.path == d.path) return null;
      d = up;
    }
  }

  /// Returns the apps below [start], sorted. An app is a folder with a
  /// `prismarine.yaml` down to [depth] levels under [start]. Hidden folders
  /// and `build` folders are not searched.
  static List<String> below(String start, {int depth = 3}) {
    final found = <String>[];
    void walk(Directory d, int level) {
      if (level > depth) return;
      final List<FileSystemEntity> entries;
      try {
        entries = d.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      for (final e in entries) {
        if (e is! Directory) continue;
        final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
        if (name.startsWith('.') || name == 'build') continue;
        if (File('${e.path}/prismarine.yaml').existsSync()) found.add(e.path);
        walk(e, level + 1);
      }
    }

    walk(Directory(start).absolute, 1);
    return found..sort();
  }

  /// The root folder of package [package] from the package config of the
  /// app. Returns null when the config is missing or lacks the package.
  String? packageRoot(String package) => packageRootIn(dir, package);

  /// The package config of the app.
  File get packageConfig => File('$dir/.dart_tool/package_config.json');

  /// True when the package config is missing or older than `pubspec.yaml`
  /// or `pubspec.lock`.
  bool get needsPubGet {
    final config = packageConfig;
    if (!config.existsSync()) return true;
    final t = config.lastModifiedSync();
    for (final f in ['pubspec.yaml', 'pubspec.lock']) {
      final p = File('$dir/$f');
      if (p.existsSync() && p.lastModifiedSync().isAfter(t)) return true;
    }
    return false;
  }
}

/// The root folder of [package] in the package config of the package in
/// [dir]. Returns null when the config is missing or lacks the package.
String? packageRootIn(String dir, String package) {
  final config = File('$dir/.dart_tool/package_config.json');
  if (!config.existsSync()) return null;
  final j = jsonDecode(config.readAsStringSync()) as Map;
  for (final p in (j['packages'] as List).cast<Map>()) {
    if (p['name'] != package) continue;
    final root = config.uri.resolve(p['rootUri'] as String);
    var path = root.toFilePath();
    if (path.length > 1 && (path.endsWith('/') || path.endsWith(r'\'))) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }
  return null;
}

/// A `prismarine.yaml` that does not have the expected form.
class ProjectError implements Exception {
  ProjectError(this.message);
  final String message;
  @override
  String toString() => message;
}

String _string(Map m, String key, String where, {String? or}) {
  final v = m[key];
  if (v == null && or != null) return or;
  if (v is! String || v.isEmpty) {
    throw ProjectError('$where: $key must be a string.');
  }
  return v;
}

List<String> _strings(Map m, String key, String where) {
  final v = m[key];
  if (v == null) return const [];
  if (v is String) return [v];
  if (v is! List) throw ProjectError('$where: $key must be a list.');
  return [for (final e in v) '$e'];
}

void _onlyKeys(Map m, Set<String> keys, String where) {
  for (final k in m.keys) {
    if (!keys.contains(k)) {
      throw ProjectError(
        '$where: unknown key "$k". The keys are ${keys.join(', ')}.',
      );
    }
  }
}

/// A program tree that cooks into shader bundles and their records.
class ShaderEntry {
  ShaderEntry._(
    this.id,
    this.package,
    this.programs,
    this.includes,
    this.manifest,
    this.out,
    this.backends,
    this.shard,
    this.impellercArgs,
    this.constantsAsDefines,
    this.entryOptions,
  );

  factory ShaderEntry._parse(String id, Map m, String file) {
    final where = '$file: shaders.$id';
    _onlyKeys(m, const {
      'package',
      'programs',
      'includes',
      'manifest',
      'out',
      'backends',
      'shard',
      'impellerc-args',
      'entry-options',
      'constants',
    }, where);
    final constants = _string(m, 'constants', where, or: 'specialize');
    if (constants != 'specialize' && constants != 'defines') {
      throw ProjectError('$where: constants is specialize or defines.');
    }
    final backends = m.containsKey('backends')
        ? _strings(m, 'backends', where)
        : const ['metal', 'vulkan'];
    for (final b in backends) {
      if (b != 'metal' && b != 'vulkan') {
        throw ProjectError('$where: backend "$b" is not metal or vulkan.');
      }
    }
    final options = m['entry-options'] ?? const {};
    if (options is! Map ||
        options.entries.any((e) => e.key is! String || e.value is! bool)) {
      throw ProjectError('$where: entry-options maps names to true or false.');
    }
    final shard = m['shard'] ?? 25;
    if (shard is! int || shard < 1) {
      throw ProjectError('$where: shard must be a positive number.');
    }
    if (m['programs'] != null && m['manifest'] != null) {
      throw ProjectError('$where: set programs or manifest, not both.');
    }
    if (m['programs'] == null && m['manifest'] == null) {
      throw ProjectError('$where: set programs or manifest.');
    }
    if (m['includes'] != null && m['programs'] == null) {
      throw ProjectError('$where: includes needs programs.');
    }
    return ShaderEntry._(
      id,
      m['package'] == null ? null : _string(m, 'package', where),
      m['programs'] == null ? null : _string(m, 'programs', where),
      m['includes'] == null ? const [] : _strings(m, 'includes', where),
      m['manifest'] == null ? null : _string(m, 'manifest', where),
      _string(m, 'out', where),
      backends,
      shard,
      _strings(m, 'impellerc-args', where),
      constants == 'defines',
      {for (final e in options.entries) e.key as String: e.value as bool},
    );
  }

  final String id;

  /// The package whose folder holds [programs] or [manifest], or null for
  /// the app.
  final String? package;

  /// A program tree of prismarine_shaders, or null for a [manifest].
  final String? programs;

  /// The packages whose `shaders/programs` holds `bodies` folders that the
  /// programs include, none by default.
  final List<String> includes;

  /// A shader bundle manifest of impellerc, or null for [programs]. Its
  /// files are relative to the folder of the package.
  final String? manifest;

  /// The output folder of a program tree, or the bundle file of a manifest,
  /// relative to the app.
  final String out;

  /// The backends of the bundles, `metal` and `vulkan` by default.
  final List<String> backends;
  final int shard;
  final List<String> impellercArgs;

  /// True when the specialization constants of the programs compile as
  /// defines, one form for each combination of their values, for an engine
  /// without specialization constants. The key `constants` is `specialize`
  /// by default or `defines`.
  final bool constantsAsDefines;

  /// The options of each impellerc bundle entry, such as
  /// `metal_preserve_invariance` and `spirv_optimize`, none by default.
  final Map<String, bool> entryOptions;

  /// The folder of the program tree. Throws a [ProjectError] when the
  /// package is not in the package config of [project].
  String programsDir(Project project) => '${baseDir(project)}/$programs';

  /// The program folders of [includes]. Throws a [ProjectError] when a
  /// package is not in the package config of [project] or has no such folder.
  List<String> includeDirs(Project project) => [
    for (final name in includes)
      if (project.packageRoot(name) case final root?
          when Directory('$root/shaders/programs').existsSync())
        '$root/shaders/programs'
      else
        throw ProjectError(
          'shaders.$id: includes: no package $name with a folder '
          'shaders/programs in the package config of the app.',
        ),
  ];

  /// The folder of [package], or of the app when [package] is null. Throws a
  /// [ProjectError] when the package is not in the package config.
  String baseDir(Project project) {
    final base = package == null ? project.dir : project.packageRoot(package!);
    if (base == null) {
      throw ProjectError(
        'shaders.$id: the app does not depend on $package. Add it to '
        'pubspec.yaml.',
      );
    }
    return base;
  }

  /// The source files and folders of the entry, the inputs of its key.
  List<String> sources(Project project) {
    if (programs != null) {
      return [programsDir(project), ...includeDirs(project)];
    }
    final base = baseDir(project);
    final m = File('$base/$manifest');
    if (!m.existsSync()) {
      throw ProjectError('shaders.$id: no manifest ${m.path}.');
    }
    final dirs = <String>{};
    final j = jsonDecode(m.readAsStringSync());
    if (j is Map) {
      for (final e in j.values) {
        if (e is Map && e['file'] is String) {
          dirs.add(File('$base/${e['file']}').parent.path);
        }
      }
    }
    return [m.path, ...(dirs.toList()..sort())];
  }

  String outDir(Project project) => '${project.dir}/$out';

  /// The settings of the entry as JSON, for the key of its stamp.
  String get settings => jsonEncode({
    'manifest': ?manifest,
    'backends': backends,
    'shard': shard,
    'impellerc-args': impellercArgs,
    if (entryOptions.isNotEmpty) 'entry-options': entryOptions,
    if (constantsAsDefines) 'constants': 'defines',
  });
}

/// A command that prepares assets of the app outside its bundle, such as a
/// download and conversion of a scene.
class AssetStep {
  AssetStep._(
    this.id,
    this.run,
    this.out,
    this.outEnv,
    this.inputs,
    this.exists,
    this.current,
  );

  factory AssetStep._parse(String id, Map m, String file) {
    final where = '$file: assets.$id';
    _onlyKeys(m, const {
      'run',
      'out',
      'out-env',
      'inputs',
      'exists',
      'current',
    }, where);
    final run = _strings(m, 'run', where);
    if (run.isEmpty) throw ProjectError('$where: run is empty.');
    return AssetStep._(
      id,
      run,
      _string(m, 'out', where),
      m['out-env'] == null ? null : _string(m, 'out-env', where),
      _strings(m, 'inputs', where),
      _strings(m, 'exists', where),
      _strings(m, 'current', where),
    );
  }

  final String id;

  /// Paths that a complete output folder holds. An output folder without a
  /// stamp that holds all of them counts as current. The step does not run
  /// then.
  final List<String> exists;

  /// The command and its arguments. `{out}` becomes the output folder.
  final List<String> run;

  /// A command that exits with 0 when the output is current, run before
  /// [run]; empty when the step's stamp decides. A step with it keeps no
  /// stamp: its own tool knows what of its output is stale, as a step whose
  /// inputs are too large to hash on every run does. `{out}` becomes the
  /// output folder.
  final List<String> current;

  /// The output folder. `{data}` becomes [dataHome], and a relative folder is
  /// in the folder of the app.
  final String out;

  /// The environment variable that sets the output folder in place of [out].
  final String? outEnv;

  /// Files and folders of the app and `package:<name>` for the `lib` folder
  /// of a package.
  final List<String> inputs;

  /// The output folder for the environment [env]. [appDir] is the folder of
  /// the app, which a relative [out] is in.
  String outDir(Map<String, String> env, {String? appDir}) {
    final set = outEnv == null ? null : env[outEnv];
    if (set != null && set.isNotEmpty) return set;
    final dir = out.contains('{data}')
        ? out.replaceAll('{data}', dataHome(env))
        : out;
    // A relative folder is in the app's own folder.
    return appDir == null || File(dir).isAbsolute ? dir : '$appDir/$dir';
  }

  /// The command with `{out}` replaced by [outDir].
  List<String> command(String outDir) => [
    for (final a in run) a.replaceAll('{out}', outDir),
  ];

  /// [current] with `{out}` replaced by [outDir].
  List<String> currentCommand(String outDir) => [
    for (final a in current) a.replaceAll('{out}', outDir),
  ];

  /// The paths of [inputs] for [project]. Throws a [ProjectError] for a
  /// package that the app does not depend on.
  List<String> inputPaths(Project project) => [
    for (final i in inputs)
      if (i.startsWith('package:'))
        '${project.packageRoot(i.substring(8)) ?? (throw ProjectError('assets.$id: the app does not depend on ${i.substring(8)}.'))}/lib'
      else
        '${project.dir}/$i',
  ];
}
