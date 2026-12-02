import 'package:prismarine_cargo/prismarine_cargo.dart';
import 'package:test/test.dart';

void main() {
  const vswhere =
      r'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe';
  String? Function(List<String>) fake(Map<String, String> answers) =>
      (c) => answers[c.last];

  test('the generator of Visual Studio 2026 has its year, not its product '
      'line version 18', () {
    final vs = VisualStudio.find(
      fake({
        'installationPath':
            r'C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools'
            '\r\n',
        'installationVersion': '18.11.12402.416\r\n',
        'catalog_productLineVersion': '18',
      }),
      const {},
      exists: (p) => p == vswhere,
    )!;
    expect(vs.generator, 'Visual Studio 18 2026');
    expect(
      vs.cmake,
      r'C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools'
      r'\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe',
    );
  });

  test('Visual Studio 2022 and an unknown major version', () {
    expect(
      const VisualStudio('C:/vs', '17.14.37906.3').generator,
      'Visual Studio 17 2022',
    );
    expect(const VisualStudio('C:/vs', '19.0.1').generator, isNull);
  });

  test('no vswhere means no Visual Studio', () {
    expect(
      VisualStudio.find(fake(const {}), const {}, exists: (_) => false),
      isNull,
    );
  });

  test('the generators of cmake --help', () {
    const help = '''
Generators

The following generators are available on this platform (* marks default):
* Visual Studio 18 2026        = Generates Visual Studio 2026 project files.
                                 Use -A option to specify architecture.
  Visual Studio 17 2022        = Generates Visual Studio 2022 project files.
  Visual Studio 15 2017 [arch] = Generates Visual Studio 2017 project files.
''';
    expect(cmakeHasGenerator(help, 'Visual Studio 18 2026'), isTrue);
    expect(cmakeHasGenerator(help, 'Visual Studio 17 2022'), isTrue);
    expect(cmakeHasGenerator(help, 'Visual Studio 15 2017'), isTrue);
    expect(cmakeHasGenerator(help, 'Visual Studio 18 18'), isFalse);
    expect(cmakeHasGenerator(help, 'Visual Studio 16 2019'), isFalse);
  });
}
