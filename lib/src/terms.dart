// Each Dart object becomes one SMT term. Sharing a subexpression never
// duplicates its entire tree or invents another variable in the query.
sealed class _Term {
  const _Term(this.op, this.args);
  final String op;
  final List<_Term> args;
}

/// An expression over mathematical integers. No host-width wrapping occurs.
final class SmtInt extends _Term {
  /// Creates a variable. Equal names denote the same integer in one problem.
  /// The label is local to Dart and is never interpolated into SMT-LIB.
  SmtInt.variable(String name)
    : label = name,
      literal = null,
      super('', const []);

  /// Creates an arbitrary-precision integer constant.
  SmtInt.number(BigInt value)
    : literal = value,
      label = null,
      super('', const []);

  /// Creates a constant from a Dart integer.
  SmtInt.value(int value) : this.number(BigInt.from(value));

  SmtInt._(super.op, super.args) : label = null, literal = null;

  /// Original variable label, if this is a variable.
  final String? label;

  /// Constant value, if this is a literal.
  final BigInt? literal;

  /// Adds two terms.
  SmtInt operator +(SmtInt other) => SmtInt._('+', [this, other]);

  /// Subtracts the right term.
  SmtInt operator -(SmtInt other) => SmtInt._('-', [this, other]);

  /// Negates the term.
  SmtInt operator -() => SmtInt._('-', [this]);

  /// Multiplies two terms, including two variables.
  SmtInt operator *(SmtInt other) => SmtInt._('*', [this, other]);

  /// Symbolic equality. Dart's `==` still compares object identity.
  SmtBool eq(SmtInt other) => SmtBool._('=', [this, other]);

  /// Strict lower comparison.
  SmtBool lt(SmtInt other) => SmtBool._('<', [this, other]);

  /// Inclusive lower comparison.
  SmtBool le(SmtInt other) => SmtBool._('<=', [this, other]);

  /// Strict upper comparison.
  SmtBool gt(SmtInt other) => other.lt(this);

  /// Inclusive upper comparison.
  SmtBool ge(SmtInt other) => other.le(this);
}

/// An integer comparison or logical combination of constraints.
final class SmtBool extends _Term {
  SmtBool._(super.op, super.args);

  /// Requires both constraints.
  SmtBool and(SmtBool other) => SmtBool._('and', [this, other]);

  /// Requires at least one constraint.
  SmtBool or(SmtBool other) => SmtBool._('or', [this, other]);

  /// Logical negation.
  SmtBool not() => SmtBool._('not', [this]);
}

/// A conjunction of integer constraints in the quantifier-free QF_NIA logic.
final class SmtProblem {
  /// Freezes [constraints] and prepares a query with generated identifiers.
  SmtProblem(Iterable<SmtBool> constraints)
    : _constraints = List.unmodifiable(constraints) {
    final symbols = <String, String>{};
    final refs = <_Term, String>{};
    final lines = StringBuffer();
    for (final predicate in _constraints) {
      // Iterative postorder also handles long left-associated sums.
      final stack = <_Term>[predicate];
      while (stack.isNotEmpty) {
        final t = stack.last;
        if (refs.containsKey(t)) {
          stack.removeLast();
          continue;
        }
        if (t.args.any((a) => !refs.containsKey(a))) {
          stack.addAll(t.args.reversed);
          continue;
        }
        stack.removeLast();
        if (t case SmtInt(label: final name?)) {
          refs[t] = symbols.putIfAbsent(name, () {
            final id = 'v${symbols.length}';
            lines.writeln('(declare-const $id Int)');
            return id;
          });
        } else if (t case SmtInt(literal: final n?)) {
          refs[t] = n.isNegative ? '(- ${-n})' : n.toString();
        } else {
          final id = 't${refs.length}';
          final args = t.args.map((a) => refs[a]!).join(' ');
          final sort = t is SmtInt ? 'Int' : 'Bool';
          lines.writeln('(define-fun $id () $sort (${t.op} $args))');
          refs[t] = id;
        }
      }
      lines.writeln('(assert ${refs[predicate]})');
    }
    _order = refs.keys.toList(growable: false);
    variables = Map.unmodifiable(symbols);
    declarations = lines.toString();
  }

  final List<SmtBool> _constraints;
  late final List<_Term> _order;

  /// Maps original Dart labels to safe SMT-LIB symbols, in declaration order.
  late final Map<String, String> variables;

  /// SMT-LIB declarations, definitions and assertions without session commands.
  late final String declarations;

  /// A standalone SMT-LIB script for inspecting or reproducing the decision.
  String toSmtLib() => '(set-logic QF_NIA)\n$declarations(check-sat)\n';

  /// Checks an assignment against every original assertion using Dart BigInt.
  /// A partial assignment never satisfies a query.
  bool accepts(Map<String, BigInt> assignment) {
    if (!variables.keys.every(assignment.containsKey)) return false;
    final values = <_Term, Object>{};
    for (final t in _order) {
      BigInt number(int i) => values[t.args[i]]! as BigInt;
      bool boolean(int i) => values[t.args[i]]! as bool;
      values[t] = switch (t.op) {
        '' => (t as SmtInt).literal ?? assignment[t.label]!,
        '+' => number(0) + number(1),
        '-' when t.args.length == 1 => -number(0),
        '-' => number(0) - number(1),
        '*' => number(0) * number(1),
        '<' => number(0) < number(1),
        '<=' => number(0) <= number(1),
        '=' => number(0) == number(1),
        'and' => boolean(0) && boolean(1),
        'or' => boolean(0) || boolean(1),
        'not' => !boolean(0),
        _ => throw StateError('Unexpected term ${t.op}'),
      };
    }
    return _constraints.every((c) => values[c] == true);
  }
}
