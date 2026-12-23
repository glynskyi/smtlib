import 'package:smtlib/smtlib.dart';

Future<void> main(List<String> args) async {
  final credit = SmtInt.variable('credit');
  final amount = SmtInt.variable('amount');
  final zero = SmtInt.value(0);

  // Can returning the original balance ever violate a debit contract?
  final problem = SmtProblem([
    amount.ge(zero),
    amount.le(credit),
    credit.eq(credit - amount).not(),
  ]);
  final backend = args.isEmpty
      ? SmtBackend.z3
      : SmtBackend.values.byName(args.single);
  final solver = await SmtSolver.start(backend);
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
