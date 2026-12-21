/// Minimal, zero-dependency SQLite 3 binding over `dart:ffi` using the OS's
/// system `libsqlite3` (shipped on iOS, macOS, Linux, and Android) and `libc`
/// allocation — no undeclared transitive packages or CocoaPods changes.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

// SQLite 3 C constants.
const int _sqliteOk = 0;
const int _sqliteRow = 100;
const int _sqliteDone = 101;
const int _sqliteOpenReadWrite = 0x00000002;
const int _sqliteOpenCreate = 0x00000004;
const int _sqliteOpenFullMutex = 0x00010000;
const int _sqliteInteger = 1;
const int _sqliteFloat = 2;
const int _sqliteText = 3;
const int _sqliteNull = 5;

/// `SQLITE_TRANSIENT` (`(sqlite3_destructor_type)-1`): instructs SQLite to
/// immediately copy bound UTF-8 bytes so we can free the Dart-allocated buffer
/// right after `sqlite3_bind_text`.
final Pointer<Void> _sqliteTransient = Pointer<Void>.fromAddress(-1);

class SqliteException implements Exception {
  SqliteException(this.code, this.message);
  final int code;
  final String message;

  @override
  String toString() => 'SqliteException($code): $message';
}

final class _Bindings {
  _Bindings._(DynamicLibrary sqlite, DynamicLibrary libc)
    : openV2 = sqlite.lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Pointer<Void>>, Int32, Pointer<Uint8>),
        int Function(Pointer<Uint8>, Pointer<Pointer<Void>>, int, Pointer<Uint8>)
      >('sqlite3_open_v2'),
      closeV2 = sqlite.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>('sqlite3_close_v2'),
      errmsg = sqlite.lookupFunction<Pointer<Uint8> Function(Pointer<Void>), Pointer<Uint8> Function(Pointer<Void>)>(
        'sqlite3_errmsg',
      ),
      prepareV2 = sqlite.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Pointer<Pointer<Void>>, Pointer<Pointer<Uint8>>),
        int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Pointer<Void>>, Pointer<Pointer<Uint8>>)
      >('sqlite3_prepare_v2'),
      step = sqlite.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>('sqlite3_step'),
      finalize = sqlite.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>('sqlite3_finalize'),
      bindNull = sqlite.lookupFunction<Int32 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(
        'sqlite3_bind_null',
      ),
      bindInt64 = sqlite.lookupFunction<Int32 Function(Pointer<Void>, Int32, Int64), int Function(Pointer<Void>, int, int)>(
        'sqlite3_bind_int64',
      ),
      bindDouble = sqlite.lookupFunction<
        Int32 Function(Pointer<Void>, Int32, Double),
        int Function(Pointer<Void>, int, double)
      >('sqlite3_bind_double'),
      bindText = sqlite.lookupFunction<
        Int32 Function(Pointer<Void>, Int32, Pointer<Uint8>, Int32, Pointer<Void>),
        int Function(Pointer<Void>, int, Pointer<Uint8>, int, Pointer<Void>)
      >('sqlite3_bind_text'),
      columnCount = sqlite.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'sqlite3_column_count',
      ),
      columnName = sqlite.lookupFunction<
        Pointer<Uint8> Function(Pointer<Void>, Int32),
        Pointer<Uint8> Function(Pointer<Void>, int)
      >('sqlite3_column_name'),
      columnType = sqlite.lookupFunction<Int32 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(
        'sqlite3_column_type',
      ),
      columnInt64 = sqlite.lookupFunction<Int64 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(
        'sqlite3_column_int64',
      ),
      columnDouble = sqlite.lookupFunction<Double Function(Pointer<Void>, Int32), double Function(Pointer<Void>, int)>(
        'sqlite3_column_double',
      ),
      columnText = sqlite.lookupFunction<
        Pointer<Uint8> Function(Pointer<Void>, Int32),
        Pointer<Uint8> Function(Pointer<Void>, int)
      >('sqlite3_column_text'),
      columnBytes = sqlite.lookupFunction<Int32 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(
        'sqlite3_column_bytes',
      ),
      calloc = libc.lookupFunction<Pointer<Void> Function(UintPtr, UintPtr), Pointer<Void> Function(int, int)>(
        'calloc',
      ),
      free = libc.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');

  static _Bindings? _cached;

  static _Bindings load() => _cached ??= _Bindings._(_openSqliteLib(), _openLibc());

  static DynamicLibrary _openSqliteLib() {
    if (Platform.isIOS || Platform.isMacOS) {
      return DynamicLibrary.open('/usr/lib/libsqlite3.dylib');
    }
    if (Platform.isAndroid) {
      return DynamicLibrary.open('libsqlite3.so');
    }
    if (Platform.isLinux) {
      try {
        return DynamicLibrary.open('libsqlite3.so.0');
      } on ArgumentError {
        return DynamicLibrary.open('libsqlite3.so');
      }
    }
    if (Platform.isWindows) {
      return DynamicLibrary.open('sqlite3.dll');
    }
    return DynamicLibrary.process();
  }

  static DynamicLibrary _openLibc() {
    if (Platform.isAndroid) return DynamicLibrary.open('libc.so');
    if (Platform.isWindows) return DynamicLibrary.open('msvcrt.dll');
    return DynamicLibrary.process();
  }

  final int Function(Pointer<Uint8>, Pointer<Pointer<Void>>, int, Pointer<Uint8>) openV2;
  final int Function(Pointer<Void>) closeV2;
  final Pointer<Uint8> Function(Pointer<Void>) errmsg;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Pointer<Void>>, Pointer<Pointer<Uint8>>) prepareV2;
  final int Function(Pointer<Void>) step;
  final int Function(Pointer<Void>) finalize;
  final int Function(Pointer<Void>, int) bindNull;
  final int Function(Pointer<Void>, int, int) bindInt64;
  final int Function(Pointer<Void>, int, double) bindDouble;
  final int Function(Pointer<Void>, int, Pointer<Uint8>, int, Pointer<Void>) bindText;
  final int Function(Pointer<Void>) columnCount;
  final Pointer<Uint8> Function(Pointer<Void>, int) columnName;
  final int Function(Pointer<Void>, int) columnType;
  final int Function(Pointer<Void>, int) columnInt64;
  final double Function(Pointer<Void>, int) columnDouble;
  final Pointer<Uint8> Function(Pointer<Void>, int) columnText;
  final int Function(Pointer<Void>, int) columnBytes;
  final Pointer<Void> Function(int, int) calloc;
  final void Function(Pointer<Void>) free;
}

class LocalSqlite {
  LocalSqlite._(this._b, this._db);

  final _Bindings _b;
  Pointer<Void> _db;
  bool _closed = false;

  bool get isClosed => _closed;

  static LocalSqlite open(String path) {
    final b = _Bindings.load();
    final dbOut = b.calloc(1, sizeOf<Pointer<Void>>()).cast<Pointer<Void>>();
    if (dbOut == nullptr) throw StateError('sqlite handle allocation failed');
    final (pathPtr, _) = _allocUtf8(b, path);
    try {
      final rc = b.openV2(
        pathPtr,
        dbOut,
        _sqliteOpenReadWrite | _sqliteOpenCreate | _sqliteOpenFullMutex,
        nullptr,
      );
      final handle = dbOut.value;
      if (rc != _sqliteOk || handle == nullptr) {
        final msg = handle == nullptr ? 'open failed' : _readCString(b.errmsg(handle));
        if (handle != nullptr) b.closeV2(handle);
        throw SqliteException(rc, msg);
      }
      final db = LocalSqlite._(b, handle);
      try {
        db.execute('PRAGMA busy_timeout = 3000');
        db.execute('PRAGMA journal_mode = WAL');
        db.execute('PRAGMA synchronous = NORMAL');
        db.execute('PRAGMA foreign_keys = ON');
      } on Object {
        db.close();
        rethrow;
      }
      return db;
    } finally {
      b.free(pathPtr.cast());
      b.free(dbOut.cast());
    }
  }

  /// Executes a single SQL statement with optional positional `?` parameters.
  void execute(String sql, [List<Object?> params = const []]) {
    _ensureOpen();
    final stmt = _prepare(sql);
    try {
      _bindAll(stmt, params);
      while (true) {
        final rc = _b.step(stmt);
        if (rc == _sqliteDone) return;
        if (rc == _sqliteRow) continue;
        throw SqliteException(rc, _lastError());
      }
    } finally {
      _b.finalize(stmt);
    }
  }

  /// Runs a SELECT query and returns rows as `Map<String, Object?>`.
  List<Map<String, Object?>> query(String sql, [List<Object?> params = const []]) {
    _ensureOpen();
    final stmt = _prepare(sql);
    try {
      _bindAll(stmt, params);
      final cols = _b.columnCount(stmt);
      final names = [for (var i = 0; i < cols; i++) _readCString(_b.columnName(stmt, i))];
      final rows = <Map<String, Object?>>[];
      while (true) {
        final rc = _b.step(stmt);
        if (rc == _sqliteDone) return rows;
        if (rc != _sqliteRow) throw SqliteException(rc, _lastError());
        final row = <String, Object?>{};
        for (var i = 0; i < cols; i++) {
          row[names[i]] = _readColumn(stmt, i);
        }
        rows.add(row);
      }
    } finally {
      _b.finalize(stmt);
    }
  }

  /// Runs [action] inside an `IMMEDIATE` transaction, rolling back on error.
  T transaction<T>(T Function() action) {
    execute('BEGIN IMMEDIATE');
    try {
      final result = action();
      execute('COMMIT');
      return result;
    } on Object {
      try {
        execute('ROLLBACK');
      } on Object {
        // Ignore rollback failure when the database itself failed.
      }
      rethrow;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (_db != nullptr) {
      _b.closeV2(_db);
      _db = nullptr;
    }
  }

  void _ensureOpen() {
    if (_closed || _db == nullptr) throw StateError('SQLite database is closed');
  }

  String _lastError() => _db == nullptr ? 'database closed' : _readCString(_b.errmsg(_db));

  Pointer<Void> _prepare(String sql) {
    final stmtOut = _b.calloc(1, sizeOf<Pointer<Void>>()).cast<Pointer<Void>>();
    if (stmtOut == nullptr) throw StateError('sqlite stmt allocation failed');
    final (sqlPtr, byteLen) = _allocUtf8(_b, sql);
    try {
      final rc = _b.prepareV2(_db, sqlPtr, byteLen, stmtOut, nullptr);
      if (rc != _sqliteOk) {
        final msg = _lastError();
        if (stmtOut.value != nullptr) _b.finalize(stmtOut.value);
        throw SqliteException(rc, '$msg (sql: $sql)');
      }
      return stmtOut.value;
    } finally {
      _b.free(sqlPtr.cast());
      _b.free(stmtOut.cast());
    }
  }

  void _bindAll(Pointer<Void> stmt, List<Object?> params) {
    for (var i = 0; i < params.length; i++) {
      final idx = i + 1;
      final value = params[i];
      final int rc;
      if (value == null) {
        rc = _b.bindNull(stmt, idx);
      } else if (value is int) {
        rc = _b.bindInt64(stmt, idx, value);
      } else if (value is bool) {
        rc = _b.bindInt64(stmt, idx, value ? 1 : 0);
      } else if (value is double) {
        rc = _b.bindDouble(stmt, idx, value);
      } else if (value is String) {
        final (ptr, len) = _allocUtf8(_b, value);
        try {
          rc = _b.bindText(stmt, idx, ptr, len, _sqliteTransient);
        } finally {
          _b.free(ptr.cast());
        }
      } else {
        throw ArgumentError('Unsupported SQLite parameter type: ${value.runtimeType}');
      }
      if (rc != _sqliteOk) throw SqliteException(rc, _lastError());
    }
  }

  Object? _readColumn(Pointer<Void> stmt, int index) {
    return switch (_b.columnType(stmt, index)) {
      _sqliteNull => null,
      _sqliteInteger => _b.columnInt64(stmt, index),
      _sqliteFloat => _b.columnDouble(stmt, index),
      _sqliteText => _readSizedUtf8(_b.columnText(stmt, index), _b.columnBytes(stmt, index)),
      _ => _readSizedUtf8(_b.columnText(stmt, index), _b.columnBytes(stmt, index)),
    };
  }

  static (Pointer<Uint8>, int) _allocUtf8(_Bindings b, String text) {
    final encoded = utf8.encode(text);
    final raw = b.calloc(1, encoded.length + 1).cast<Uint8>();
    if (raw == nullptr) throw StateError('UTF-8 buffer allocation failed');
    if (encoded.isNotEmpty) {
      raw.asTypedList(encoded.length).setAll(0, encoded);
    }
    raw[encoded.length] = 0;
    return (raw, encoded.length);
  }

  static String _readCString(Pointer<Uint8> ptr) {
    if (ptr == nullptr) return '';
    var len = 0;
    while (ptr[len] != 0) {
      len++;
    }
    if (len == 0) return '';
    return utf8.decode(Uint8List.fromList(ptr.asTypedList(len)), allowMalformed: true);
  }

  static String _readSizedUtf8(Pointer<Uint8> ptr, int length) {
    if (ptr == nullptr || length <= 0) return '';
    return utf8.decode(Uint8List.fromList(ptr.asTypedList(length)), allowMalformed: true);
  }
}
