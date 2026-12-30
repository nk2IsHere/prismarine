import 'package:prismarine_programs/host.dart';
import 'package:test/test.dart';

import 'cases.dart';
import 'programs/sample.dart';

void main() {
  partCases(
    (host) => HostPart.direct(
      WorkPart.new,
      input: 64,
      output: 64,
      requests: 64,
      onAsk: host.serve,
      onLog: host.log.add,
    ),
  );

  test('a part that throws at its start gives the reason', () {
    expect(
      () => HostPart.direct(BadStartPart.new),
      throwsA(
        isA<ProgramException>().having(
          (e) => e.reason,
          'reason',
          contains('the start throws'),
        ),
      ),
    );
  });
}
