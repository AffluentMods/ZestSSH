import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';

// Plain Dart (no Flutter import): tool/repro scripts run it in a bare VM.

/// A database file served from an isolate of its own, as
/// `NativeDatabase.createInBackground` serves it, with two differences that
/// make quitting the app safe:
///
///  1. Closing it waits until its isolate has ended, so the SQLite connection
///     is closed for certain (`sqlite3_close_v2` has returned) when the close
///     returns. drift's own close returns once its isolate has been ASKED to
///     close the connection.
///  2. With [closeWhenAppIsolateEnds] false, the isolate does not close the
///     connection by itself when the isolate that uses it ends.
///
/// Why: drift registers SQL functions on every connection (regexp, the math
/// functions), and with package:sqlite3 2.x each has a Dart `xDestroy`
/// callback that SQLite calls while the connection closes. When an app quits
/// with a database still open, its root isolate ends, drift's server sees its
/// last client go and closes the connection by itself, while the engine shuts
/// the Dart VM down. A Dart callback called after that has begun aborts the
/// process ("GetFfiCallbackMetadata called after shutdown", or "Cannot invoke
/// native callback while unwind error propagates" where the kill lands inside
/// one; see dartbug.com/61887). So the app closes every database, and sees
/// each isolate end, BEFORE it asks the system to end it
/// ([BackgroundDatabases.closeAll]); and where it is ended without that (the
/// system ends it first), the connection is left open rather than closed
/// under a VM that is shutting down. A process that ends with a connection
/// open loses nothing: every committed transaction is already in the file or
/// its write-ahead log, and SQLite (SQLCipher too, whose pages are encrypted
/// as they are written and whose log holds encrypted pages) replays or drops
/// what the log holds the next time the file is opened.
class BackgroundDatabase {
  BackgroundDatabase._(this._name);

  final String _name;
  final Completer<void> _ended = Completer<void>();
  Future<void> Function()? _close;
  late final QueryExecutor _root;
  late final QueryExecutor executor;

  /// Completes once the database's isolate has ended (or never started).
  Future<void> get ended => _ended.future;

  /// Whether the database's isolate has ended.
  bool get hasEnded => _ended.isCompleted;

  /// What closes this database as a whole: the database built on [executor]
  /// (its `close`, which also ends its stream queries). Without it,
  /// [BackgroundDatabases.closeAll] closes the executor.
  void closeWith(Future<void> Function() close) => _close = close;

  void _markEnded() {
    if (!_ended.isCompleted) _ended.complete();
    BackgroundDatabases._open.remove(this);
  }

  @override
  String toString() => 'BackgroundDatabase($_name)';
}

/// The databases this isolate has opened on isolates of their own, and the
/// close of all of them as the app quits.
abstract final class BackgroundDatabases {
  static final Set<BackgroundDatabase> _open = <BackgroundDatabase>{};

  /// How long a close waits for the database's isolate to end once the
  /// connection has been asked to close. It ends within milliseconds.
  static const isolateEndLimit = Duration(seconds: 2);

  /// The databases whose isolate is still running.
  static int get openCount => _open.length;

  /// Closes every database still open and waits, at most [limit], until each
  /// one's isolate has ended. True when all of them ended in time. A close
  /// that fails is left: the app quits all the same.
  static Future<bool> closeAll({required Duration limit}) async {
    final open = _open.toList();
    if (open.isEmpty) return true;
    Future<void> closeOne(BackgroundDatabase db) async {
      try {
        await (db._close ?? db.executor.close)();
      } catch (_) {
        // Its isolate is still waited for below.
      }
      await db.ended;
    }

    try {
      await Future.wait(open.map(closeOne)).timeout(limit);
      return true;
    } on TimeoutException {
      return false;
    }
  }
}

/// Opens [file] on an isolate of its own. [isolateSetup] runs on that isolate
/// first (to choose the SQLite library), [setup] on each connection it opens
/// (a key, pragmas), as with `NativeDatabase.createInBackground`.
///
/// [closeWhenAppIsolateEnds]: whether the isolate closes the connection by
/// itself when the isolate that uses it ends without closing it. That is
/// drift's default, and what a hot restart in a debug build needs (the old
/// connection would otherwise hold the file); in a release build it is what
/// raced the VM's shutdown, so it is left to the app's own close.
BackgroundDatabase openBackgroundDatabase(
  File file, {
  IsolateSetup? isolateSetup,
  DatabaseSetup? setup,
  required bool closeWhenAppIsolateEnds,
}) {
  final path = file.absolute.path;
  final db = BackgroundDatabase._(path);
  BackgroundDatabases._open.add(db);
  final connection = DatabaseConnection.delayed(Future.sync(() => _start(
        db,
        (ready) => _Startup(
          path: path,
          isolateSetup: isolateSetup,
          setup: setup,
          closeWhenAppIsolateEnds: closeWhenAppIsolateEnds,
          ready: ready,
        ),
      )));
  db._root = connection.executor;
  db.executor = connection.interceptWith(_CloseEndsIsolate(db));
  return db;
}

Future<DatabaseConnection> _start(BackgroundDatabase db, _Startup Function(SendPort ready) startup) async {
  final served = Completer<DriftIsolate>();
  final ready = RawReceivePort();
  final exit = RawReceivePort();
  ready.handler = (Object? message) {
    ready.close();
    if (served.isCompleted) return;
    if (message is DriftIsolate) {
      served.complete(message);
    } else {
      // An error that ended the isolate before it served the database (it is
      // sent here as [error, stack]).
      final error = message is List && message.isNotEmpty ? message.first : message;
      served.completeError(StateError('The database could not be opened on its isolate: $error'));
    }
  };
  exit.handler = (Object? _) {
    exit.close();
    ready.close();
    if (!served.isCompleted) {
      served.completeError(StateError('The database isolate ended before it served the database'));
    }
    db._markEnded();
  };
  try {
    await Isolate.spawn(
      _serve,
      startup(ready.sendPort),
      onExit: exit.sendPort,
      onError: ready.sendPort,
      debugName: 'Database isolate for ${db._name}',
    );
  } catch (e) {
    ready.close();
    exit.close();
    db._markEnded();
    return DatabaseConnection(_Unopened(StateError('The database isolate could not be started: $e')));
  }
  final DriftIsolate server;
  try {
    server = await served.future;
  } catch (e) {
    // Every query says why (drift's own background database waited for it
    // without end), and nothing is left unhandled behind the connection.
    return DatabaseConnection(_Unopened(e));
  }
  return server.connect(singleClientMode: true);
}

/// A database whose isolate failed before it served it: every use fails with
/// that error.
class _Unopened extends QueryExecutor {
  _Unopened(this._error);

  final Object _error;

  @override
  SqlDialect get dialect => SqlDialect.sqlite;

  @override
  Future<bool> ensureOpen(QueryExecutorUser user) => Future.error(_error);

  @override
  Future<List<Map<String, Object?>>> runSelect(String statement, List<Object?> args) => Future.error(_error);

  @override
  Future<int> runInsert(String statement, List<Object?> args) => Future.error(_error);

  @override
  Future<int> runUpdate(String statement, List<Object?> args) => Future.error(_error);

  @override
  Future<int> runDelete(String statement, List<Object?> args) => Future.error(_error);

  @override
  Future<void> runCustom(String statement, [List<Object?>? args]) => Future.error(_error);

  @override
  Future<void> runBatched(BatchedStatements statements) => Future.error(_error);

  @override
  TransactionExecutor beginTransaction() => throw _error;

  @override
  QueryExecutor beginExclusive() => throw _error;

  @override
  Future<void> close() async {}
}

Future<void> _serve(_Startup startup) async {
  await startup.isolateSetup?.call();
  final server = DriftIsolate.inCurrent(
    () => DatabaseConnection(NativeDatabase(File(startup.path), setup: startup.setup)),
    killIsolateWhenDone: true,
    shutdownAfterLastDisconnect: startup.closeWhenAppIsolateEnds,
  );
  startup.ready.send(server);
}

class _Startup {
  const _Startup({
    required this.path,
    required this.isolateSetup,
    required this.setup,
    required this.closeWhenAppIsolateEnds,
    required this.ready,
  });

  final String path;
  final IsolateSetup? isolateSetup;
  final DatabaseSetup? setup;
  final bool closeWhenAppIsolateEnds;
  final SendPort ready;
}

/// The database's close (not an exclusive or nested executor's, which share
/// the interceptor) waits until its isolate has ended. Once is enough: a
/// second close waits for the first.
class _CloseEndsIsolate extends QueryInterceptor {
  _CloseEndsIsolate(this._db);

  final BackgroundDatabase _db;
  Future<void>? _closing;

  @override
  Future<void> close(QueryExecutor inner) {
    if (!identical(inner, _db._root)) return inner.close();
    return _closing ??= _closeAndWait(inner);
  }

  Future<void> _closeAndWait(QueryExecutor inner) async {
    try {
      // An isolate that has already ended answers no close: whichever comes
      // first. An error of the close itself is the caller's.
      await Future.any([inner.close(), _db.ended]);
    } finally {
      await _db.ended.timeout(BackgroundDatabases.isolateEndLimit, onTimeout: () {});
    }
  }
}
