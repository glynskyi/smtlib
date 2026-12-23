# smtlib

Find a counterexample to a business rule or solve an integer constraint problem
in Dart. Use Z3 or cvc5 through the same typed API. Inspect the generated
SMT-LIB 2 script and check each returned assignment in Dart.

## Install

Use Dart 3.14 or later and run `dart pub add smtlib`. Install either
[Z3](https://github.com/Z3Prover/z3/releases) or
[cvc5](https://github.com/cvc5/cvc5/releases) on the host machine.
The package invokes the command-line executable through `dart:io`.
It has no runtime package dependencies. No executables are bundled or
downloaded. Add the binary to PATH or pass its absolute path as `executable`
to `SmtSolver.start`.

## Find a bad debit

A successful debit must subtract the requested amount. Suppose an
implementation always returns the original credit. Ask whether the
preconditions and the **negation** of the guarantee can hold together.

```dart
import 'package:smtlib/smtlib.dart';

Future<void> main() async {
  final credit = SmtInt.variable('credit');
  final amount = SmtInt.variable('amount');
  final zero = SmtInt.value(0);

  final problem = SmtProblem([
    amount.ge(zero),
    amount.le(credit),
    credit.eq(credit - amount).not(),
  ]);

  final solver = await SmtSolver.start(SmtBackend.z3);
  try {
    final answer = await solver.check(problem);
    switch (answer.status) {
      case SmtStatus.sat:
        print('Counterexample: ${answer.model}');
      case SmtStatus.unsat:
        print('No counterexample.');
      case SmtStatus.unknown:
        print('Undecided.');
    }
  } finally {
    await solver.close();
  }
}
```

For example, `credit = 1` and `amount = 1` break the rule. Different
solvers may find different valid witnesses. Change the backend to
`SmtBackend.cvc5` to try the same query with cvc5.

To reproduce a decision outside Dart, print `problem.toSmtLib()` and save it
as `case.smt2`. Run `z3 case.smt2` or `cvc5 case.smt2`. The
`problem.variables` map pairs the labels you chose with the generated symbols
in the file. Labels never become executable SMT input.

## What the answer means

- `sat` means the solver supplied a model that passed every assertion when
  evaluated again using Dart `BigInt`. Equal variable labels share one value.
- `unsat` means the solver reported no possible assignment. This package
  trusts the solver's decision and does not check a proof certificate.
- `unknown` leaves the question open. Timeouts, missing binaries, malformed
  replies and invalid assignments throw `SmtException`.

## Scope and performance

Expressions use mathematical integers with addition, subtraction, multiplication,
comparisons and Boolean combinations. Use `eq` for symbolic equality. Dart
`==` compares object identity. Model any machine bounds explicitly.
The supported fragment is quantifier-free nonlinear integer arithmetic
(QF_NIA). Some problems may exceed a solver's capabilities or time budget.

Reuse a solver for many independent calls. Each check uses a fresh push/pop
scope and has a five-second default deadline, configurable with `timeout`.
Await each call before starting another. Close the solver in `finally`.
A protocol failure or timeout invalidates the session. Start a fresh instance
to continue. This is a local process API for Dart VM tools and CI.

In a checkout, run `dart test`. Backend tests skip unavailable executables
unless `SMTLIB_REQUIRE_SOLVERS=1` is set. CI requires both solvers.
