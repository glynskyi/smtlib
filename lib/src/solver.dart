import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'terms.dart';

/// Command-line solvers with a supported incremental protocol.
enum SmtBackend {
  /// Z3 in interactive SMT-LIB mode.
  z3(['-in', '-smt2']),

  /// cvc5 with incremental solving enabled.
  cvc5(['--lang=smt2', '--incremental']);

  const SmtBackend(this.arguments);

  /// Arguments passed to the executable without a shell.
  final List<String> arguments;
}

/// Possible answers to a satisfiability query.
enum SmtStatus {
  /// A checked assignment satisfies every assertion.
  sat,

  /// The solver reported that no assignment exists.
  unsat,

  /// The solver could not decide the query.
  unknown,
}

/// A decision and the assignment for a satisfiable problem.
final class SmtResult {
  const SmtResult._(this.status, [this.model = const {}]);

  /// The reported decision. Always handle [SmtStatus.unknown].
  final SmtStatus status;

  /// Original variable names and integer values. Empty unless satisfiable.
  final Map<String, BigInt> model;
}

/// A failed solver invocation, protocol error or deadline overrun.
final class SmtException implements Exception {
  /// Creates a diagnostic.
  const SmtException(this.message, {this.missing = false});

  /// Human-readable diagnostic.
  final String message;

  /// True only when the requested executable could not be found.
  final bool missing;

  @override
  String toString() => message;
}

/// Reusable subprocess for independent [SmtProblem]s.
///
/// Await each check before starting the next one. Call [close] in a finally
/// block. I/O errors and timeouts invalidate the session.
final class SmtSolver {
  SmtSolver._(this.backend, this._process, this.timeout)
    : _lines = StreamIterator(
        _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ) {
    _process.stdin.done.ignore();
    _process.stderr.listen((chunk) {
      if (_stderr.length < 2048) {
        _stderr.addAll(chunk.take(2048 - _stderr.length));
      }
    }, onError: (Object _) {});
  }

  /// Starts one executable from PATH, or from an explicit [executable] path.
  /// The positive [timeout] covers each complete check and its model request.
  static Future<SmtSolver> start(
    SmtBackend backend, {
    String? executable,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'Must be positive');
    }
    final path = executable ?? backend.name;
    late final Process process;
    try {
      process = await Process.start(path, backend.arguments);
    } on ProcessException catch (e) {
      throw SmtException(
        'Cannot start $path: ${e.message}',
        missing: e.errorCode == 2,
      );
    }
    final session = SmtSolver._(backend, process, timeout);
    await session._run(() async {
      final reply = await session._exchange(
        '(set-option :produce-models true)\n(set-logic QF_NIA)',
      );
      if (reply.isNotEmpty) {
        throw SmtException('Unexpected solver greeting: $reply');
      }
    });
    return session;
  }

  /// Solver selected at startup.
  final SmtBackend backend;

  /// Maximum elapsed time per request.
  final Duration timeout;

  final Process _process;
  final StreamIterator<String> _lines;
  final _stderr = <int>[];
  bool _busy = false;
  bool _closed = false;

  /// Checks one problem under a fresh push/pop scope.
  ///
  /// Requests values only after SAT and independently validates them against
  /// the original constraints. Never treats an error or timeout as UNSAT.
  Future<SmtResult> check(SmtProblem problem) => _run(() async {
    final answer = await _exchange(
      '(push 1)\n${problem.declarations}(check-sat)',
    );
    final status = switch (answer) {
      'sat' => SmtStatus.sat,
      'unsat' => SmtStatus.unsat,
      'unknown' => SmtStatus.unknown,
      _ => throw SmtException('Invalid solver response: $answer'),
    };
    final symbols = problem.variables.values;
    final fetch = status == SmtStatus.sat && symbols.isNotEmpty;
    final reply = await _exchange(
      fetch ? '(get-value (${symbols.join(" ")}))\n(pop 1)' : '(pop 1)',
    );
    if (!fetch && reply.isNotEmpty) {
      throw SmtException('Unexpected solver output: $reply');
    }
    if (status != SmtStatus.sat) return SmtResult._(status);
    final model = fetch
        ? _readValues(problem.variables, reply)
        : <String, BigInt>{};
    if (!problem.accepts(model)) {
      throw SmtException(
        'Solver assignment violates the original constraints.',
      );
    }
    return SmtResult._(status, Map.unmodifiable(model));
  });

  Future<T> _run<T>(Future<T> Function() operation) async {
    if (_closed) throw StateError('Solver is closed.');
    if (_busy) throw StateError('Await the previous check first.');
    _busy = true;
    try {
      return await operation().timeout(timeout);
    } catch (e) {
      await close();
      final detail = utf8.decode(_stderr, allowMalformed: true).trim();
      final reason = e is TimeoutException
          ? 'Timed out after ${timeout.inMilliseconds} ms'
          : e.toString();
      throw SmtException(
        '${backend.name}: $reason${detail.isEmpty ? "" : " ($detail)"}',
      );
    } finally {
      _busy = false;
    }
  }

  // SMT-LIB echo delimits multiline get-value responses. Z3 removes the
  // surrounding quotes while cvc5 retains them.
  Future<String> _exchange(String commands) async {
    _process.stdin.writeln('$commands\n(echo "smtlib-end")');
    await _process.stdin.flush();
    final out = StringBuffer();
    while (await _lines.moveNext()) {
      final line = _lines.current.trim();
      if (line == 'smtlib-end' || line == '"smtlib-end"') {
        return out.toString().trim();
      }
      out.writeln(line);
      if (out.length > 1024 * 1024) {
        throw SmtException('Response exceeds 1 MiB.');
      }
    }
    throw SmtException('Solver exited before completing its response.');
  }

  /// Releases the process and its pipes. Safe to call more than once.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (_busy) {
      _process.kill(ProcessSignal.sigkill);
    } else {
      try {
        _process.stdin.writeln('(exit)');
      } on StateError {
        _process.kill(ProcessSignal.sigkill);
      }
    }
    _process.stdin.close().ignore();
    await _process.exitCode.timeout(
      const Duration(seconds: 1),
      onTimeout: () {
        _process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    await _lines.cancel();
  }
}

// get-value returns pairs in arbitrary order. Accept decimal numerals and
// the SMT-LIB form (- n), and reject any partial, duplicate or extra value.
Map<String, BigInt> _readValues(Map<String, String> labels, String response) {
  final names = {for (final e in labels.entries) e.value: e.key};
  final result = <String, BigInt>{};
  final tokens = RegExp(r'[()]|[^\s()]+').allMatches(response).iterator;
  Never invalid() =>
      throw SmtException('Invalid integer assignment: $response');
  String next() => tokens.moveNext() ? tokens.current[0]! : invalid();
  void expect(String token) {
    if (next() != token) invalid();
  }

  final digits = RegExp(r'^(0|[1-9][0-9]*)$');
  expect('(');
  for (var i = 0; i < labels.length; i++) {
    expect('(');
    final name = names.remove(next()) ?? invalid();
    var token = next();
    final negative = token == '(';
    if (negative) {
      expect('-');
      token = next();
    }
    if (!digits.hasMatch(token)) invalid();
    final value = BigInt.parse(token);
    result[name] = negative ? -value : value;
    if (negative) expect(')');
    expect(')');
  }
  expect(')');
  if (tokens.moveNext()) invalid();
  return result;
}
