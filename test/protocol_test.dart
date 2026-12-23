import 'dart:io';

import 'package:smtlib/smtlib.dart';
import 'package:test/test.dart';

Future<String> stub(String decision, String model) async {
  final dir = Directory.systemTemp.createTempSync('smtlib_fake_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final script = File('${dir.path}/solver');
  script.writeAsStringSync('''#!/bin/sh
while read -r line; do
  case "\$line" in
    "(echo "*) echo "smtlib-end" ;;
    "(check-sat)") $decision ;;
    "(get-value "*) echo '$model' ;;
    "(exit)") exit 0 ;;
  esac
done
''');
  await Process.run('chmod', ['+x', script.path]);
  return script.path;
}

void main() {
  final p = SmtProblem([SmtInt.variable('x').eq(SmtInt.value(2))]);
  group('protocol', () {
    test('unknown is distinct from unsat', () async {
      final solver = await SmtSolver.start(
        .z3,
        executable: await stub('echo unknown', ''),
      );
      addTearDown(solver.close);
      expect((await solver.check(p)).status, SmtStatus.unknown);
    });
    for (final (reason, decision, model) in [
      ('invalid witness', 'echo sat', '((v0 1))'),
      ('missing value', 'echo sat', '()'),
      ('unknown symbol', 'echo sat', '((v1 2))'),
      ('extra values', 'echo sat', '((v0 2) (v0 2))'),
      ('trailing data', 'echo sat', '((v0 2)) extra'),
      ('protocol error', 'echo broken; echo unsat', ''),
      ('early exit', 'exit 1', ''),
      ('timeout', 'while :; do :; done', ''),
    ]) {
      test('rejects $reason and closes the session', () async {
        final solver = await SmtSolver.start(
          .z3,
          executable: await stub(decision, model),
          timeout: const Duration(milliseconds: 500),
        );
        addTearDown(solver.close);
        await expectLater(solver.check(p), throwsA(isA<SmtException>()));
        await expectLater(solver.check(p), throwsStateError);
      });
    }
  }, skip: Platform.isWindows);
}
