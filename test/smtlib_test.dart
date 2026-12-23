import 'dart:io';

import 'package:smtlib/smtlib.dart';
import 'package:test/test.dart';

void main() {
  final x = SmtInt.variable('x'), y = SmtInt.variable('y');
  final zero = SmtInt.value(0);
  final one = SmtInt.value(1);
  test('labels never become SMT source, repeated names are shared', () {
    const name = 'x) (exit) (assert false) ;';
    final a = SmtInt.variable(name);
    final p = SmtProblem([a.eq(SmtInt.variable(name)), a.eq(-one)]);
    expect(p.variables, {name: 'v0'});
    expect(p.toSmtLib(), isNot(contains(name)));
    expect(p.accepts({name: -BigInt.one}), isTrue);
    expect(p.accepts({}), isFalse);
    expect(p.accepts({name: BigInt.one}), isFalse);
  });
  test('boolean operators and exact arithmetic', () {
    final p = SmtProblem([
      x.ge(zero).and(y.lt(one)).or((x * y).eq(one)),
      (x + y).gt(zero).not(),
    ]);
    expect(p.accepts({'x': BigInt.zero, 'y': BigInt.zero}), isTrue);
    expect(p.accepts({'x': BigInt.one, 'y': BigInt.one}), isFalse);
    expect(p.accepts({'x': -BigInt.one, 'y': -BigInt.one}), isTrue);
  });
  test('shared expressions are emitted once', () {
    var t = x;
    for (var i = 0; i < 80; i++) {
      t = t + t;
    }
    final p = SmtProblem([t.eq(SmtInt.number(BigInt.one << 80))]);
    expect(p.declarations.length, lessThan(6000));
    expect(p.accepts({'x': BigInt.one}), isTrue);
  });
  test('missing binary has a distinct diagnostic', () async {
    await expectLater(
      SmtSolver.start(.z3, executable: 'missing-smtlib-98376'),
      throwsA(isA<SmtException>().having((e) => e.missing, 'missing', true)),
    );
  });

  for (final backend in SmtBackend.values) {
    final available = () {
      try {
        return Process.runSync(backend.name, ['--version']).exitCode == 0;
      } on ProcessException {
        return false;
      }
    }();
    group(
      backend.name,
      () {
        late SmtSolver solver;
        setUp(() async {
          solver = await SmtSolver.start(backend);
        });
        tearDown(() async {
          await solver.close();
        });
        test('incremental SAT, UNSAT, SAT and empty scopes', () async {
          final big = -(BigInt.one << 80);
          final problem = SmtProblem([x.eq(SmtInt.number(big)), y.eq(x + one)]);
          expect((await solver.check(problem)).model, {
            'x': big,
            'y': big + BigInt.one,
          });
          expect(
            (await solver.check(SmtProblem([x.eq(one), x.lt(zero)]))).status,
            SmtStatus.unsat,
          );
          expect((await solver.check(SmtProblem([x.eq(one)]))).model, {
            'x': BigInt.one,
          });
          expect((await solver.check(SmtProblem([]))).status, SmtStatus.sat);
          expect(
            (await solver.check(SmtProblem([one.lt(zero)]))).status,
            SmtStatus.unsat,
          );
        });
        test('products and negated claims', () async {
          final problem = SmtProblem([
            x.ge(zero),
            y.ge(zero),
            (x * y).ge(zero).not(),
          ]);
          expect((await solver.check(problem)).status, SmtStatus.unsat);
        });
        test(
          'close is idempotent and concurrent queries are rejected',
          () async {
            final p = SmtProblem([x.eq(one)]);
            final answer = solver.check(p);
            await expectLater(solver.check(p), throwsStateError);
            await answer;
            await solver.close();
            await solver.close();
            await expectLater(solver.check(p), throwsStateError);
          },
        );
      },
      skip: !available && Platform.environment['SMTLIB_REQUIRE_SOLVERS'] != '1'
          ? 'Install ${backend.name} for integration tests'
          : false,
    );
  }
}
