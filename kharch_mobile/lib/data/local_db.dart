import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class LocalDb {
  static final LocalDb instance = LocalDb._internal();
  LocalDb._internal();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await _initDb();
    return _db!;
  }

  Future<Database> _initDb() async {
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, 'kharch_local.db');

    final db = await openDatabase(
      fullPath,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE transactions_cache (
            id TEXT PRIMARY KEY,
            spaceId TEXT NOT NULL,
            type TEXT NOT NULL,
            txnKind TEXT NOT NULL DEFAULT 'EXPENSE',
            amount REAL NOT NULL,
            title TEXT NOT NULL,
            category TEXT,
            importance TEXT,
            note TEXT,
            dateMs INTEGER NOT NULL,
            updatedAtMs INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE spaces_cache (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            isDefault INTEGER NOT NULL DEFAULT 0,
            payloadJson TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE merchant_mappings_cache (
            identifierKey TEXT PRIMARY KEY,
            canonicalTitle TEXT NOT NULL,
            spaceId TEXT,
            importance TEXT,
            txnKind TEXT NOT NULL DEFAULT 'EXPENSE',
            lastUsedAtMs INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE event_outbox (
            eventId TEXT PRIMARY KEY,
            eventType TEXT NOT NULL,
            payloadJson TEXT NOT NULL,
            createdAtMs INTEGER NOT NULL,
            retryCount INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'PENDING'
          )
        ''');

        await _createNotificationsTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createNotificationsTable(db);
        }
      },
    );

    await pruneOldTransactions(db);
    return db;
  }

  Future<void> _createNotificationsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS notifications_cache (
        idempotencyKey TEXT PRIMARY KEY,
        amount REAL NOT NULL,
        type TEXT NOT NULL DEFAULT 'DEBIT',
        txnKind TEXT NOT NULL DEFAULT 'EXPENSE',
        counterparty TEXT,
        referenceId TEXT,
        sourceApp TEXT,
        rawText TEXT,
        dateMs INTEGER NOT NULL,
        parseStatus TEXT,
        createdAtMs INTEGER NOT NULL,
        isDismissed INTEGER NOT NULL DEFAULT 0,
        isConverted INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  /// Keep a 90-day sliding window in local SQLite cache
  Future<void> pruneOldTransactions([Database? targetDb]) async {
    final db = targetDb ?? await database;
    final cutoffMs = DateTime.now()
        .subtract(const Duration(days: 90))
        .millisecondsSinceEpoch;
    await db.delete(
      'transactions_cache',
      where: 'dateMs < ?',
      whereArgs: [cutoffMs],
    );
    await db.delete(
      'notifications_cache',
      where: 'dateMs < ?',
      whereArgs: [cutoffMs],
    );
  }

  /// Persist notification/SMS captures pulled from the native Android pipeline.
  /// Existing rows are preserved (ignore) so user dismiss/convert flags survive
  /// every re-sync of the native local history.
  Future<void> upsertNotificationEvents(List<Map<String, dynamic>> events) async {
    if (events.isEmpty) return;
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = db.batch();

    for (final ev in events) {
      final key = (ev['idempotencyKey'] ?? ev['id'] ?? '').toString();
      if (key.isEmpty) continue;

      final rawTs = ev['timestamp'] ?? ev['dateMs'] ?? ev['date'];
      int dateMs;
      if (rawTs is int) {
        dateMs = rawTs;
      } else if (rawTs is num) {
        dateMs = rawTs.toInt();
      } else {
        dateMs = DateTime.tryParse(rawTs?.toString() ?? '')?.millisecondsSinceEpoch ?? now;
      }

      batch.insert(
        'notifications_cache',
        {
          'idempotencyKey': key,
          'amount': (ev['amount'] as num?)?.toDouble() ?? 0.0,
          'type': (ev['type'] ?? 'DEBIT').toString(),
          'txnKind': (ev['txnKind'] ?? 'EXPENSE').toString(),
          'counterparty': (ev['counterparty'] ?? 'Unknown Counterparty').toString(),
          'referenceId': ev['referenceId']?.toString(),
          'sourceApp': (ev['sourceApp'] ?? '').toString(),
          'rawText': (ev['rawText'] ?? '').toString(),
          'dateMs': dateMs,
          'parseStatus': (ev['parseStatus'] ?? 'parsed').toString(),
          'createdAtMs': now,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }

    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getCachedNotifications({int limit = 100}) async {
    final db = await database;
    final rows = await db.query(
      'notifications_cache',
      where: 'isDismissed = 0 AND isConverted = 0',
      orderBy: 'dateMs DESC',
      limit: limit,
    );
    return rows.map((r) {
      final key = r['idempotencyKey'] as String;
      return <String, dynamic>{
        'idempotencyKey': key,
        '_id': key,
        'notificationId': key,
        'amount': r['amount'],
        'type': r['type'],
        'txnKind': r['txnKind'],
        'counterparty': r['counterparty'],
        'referenceId': r['referenceId'],
        'sourceApp': r['sourceApp'],
        'rawText': r['rawText'],
        'timestamp': r['dateMs'],
        'dateMs': r['dateMs'],
        'parseStatus': r['parseStatus'],
        'isLocal': true,
      };
    }).toList();
  }

  Future<bool> hasRecentTransaction({
    required double amount,
    required String type,
    required int dateMs,
    int windowMs = 90000,
  }) async {
    final db = await database;
    final rows = await db.query(
      'transactions_cache',
      columns: ['id'],
      where: 'ABS(amount - ?) < 0.01 AND type = ? AND dateMs >= ? AND dateMs <= ?',
      whereArgs: [amount, type, dateMs - windowMs, dateMs + windowMs],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<Set<String>> getHandledNotificationKeys() async {
    final db = await database;
    final rows = await db.query(
      'notifications_cache',
      columns: ['idempotencyKey'],
      where: 'isConverted = 1 OR isDismissed = 1',
    );
    return rows.map((r) => (r['idempotencyKey'] ?? '').toString()).where((k) => k.isNotEmpty).toSet();
  }

  Future<int> markNotificationDismissed(String idempotencyKey) async {
    final db = await database;
    return db.update(
      'notifications_cache',
      {'isDismissed': 1},
      where: 'idempotencyKey = ? AND isDismissed = 0',
      whereArgs: [idempotencyKey],
    );
  }

  Future<int> markNotificationConverted(String idempotencyKey) async {
    final db = await database;
    return db.update(
      'notifications_cache',
      {'isConverted': 1},
      where: 'idempotencyKey = ? AND isConverted = 0',
      whereArgs: [idempotencyKey],
    );
  }

  Future<void> upsertTransaction(Map<String, dynamic> tx) async {
    final db = await database;
    final id = (tx['_id'] ?? tx['id'] ?? '').toString();
    if (id.isEmpty) return;

    final rawDate = tx['date'];
    final dateMs = rawDate is int
        ? rawDate
        : (DateTime.tryParse(rawDate?.toString() ?? '')?.millisecondsSinceEpoch ??
            DateTime.now().millisecondsSinceEpoch);

    await db.insert(
      'transactions_cache',
      {
        'id': id,
        'spaceId': (tx['spaceId'] ?? '').toString(),
        'type': (tx['type'] ?? 'DEBIT').toString(),
        'txnKind': (tx['txnKind'] ?? 'EXPENSE').toString(),
        'amount': (tx['amount'] as num?)?.toDouble() ?? 0.0,
        'title': (tx['title'] ?? 'Expense').toString(),
        'category': tx['category']?.toString(),
        'importance': tx['importance']?.toString(),
        'note': tx['note']?.toString(),
        'dateMs': dateMs,
        'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, dynamic>>> getCachedTransactions(String spaceId) async {
    final db = await database;
    final rows = await db.query(
      'transactions_cache',
      where: 'spaceId = ?',
      whereArgs: [spaceId],
      orderBy: 'dateMs DESC',
    );
    return rows.map((r) {
      return {
        '_id': r['id'],
        'spaceId': r['spaceId'],
        'type': r['type'],
        'txnKind': r['txnKind'],
        'amount': r['amount'],
        'title': r['title'],
        'category': r['category'],
        'importance': r['importance'],
        'note': r['note'],
        'date': DateTime.fromMillisecondsSinceEpoch(r['dateMs'] as int)
            .toIso8601String(),
      };
    }).toList();
  }

  Future<void> deleteCachedTransaction(String id) async {
    final db = await database;
    await db.delete('transactions_cache', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> enqueueOutboxEvent({
    required String eventId,
    required String eventType,
    required Map<String, dynamic> payload,
  }) async {
    final db = await database;
    await db.insert(
      'event_outbox',
      {
        'eventId': eventId,
        'eventType': eventType,
        'payloadJson': jsonEncode(payload),
        'createdAtMs': DateTime.now().millisecondsSinceEpoch,
        'retryCount': 0,
        'status': 'PENDING',
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, dynamic>>> getPendingOutboxEvents() async {
    final db = await database;
    return db.query(
      'event_outbox',
      where: "status = 'PENDING'",
      orderBy: 'createdAtMs ASC',
    );
  }

  Future<void> markOutboxDone(String eventId) async {
    final db = await database;
    await db.delete('event_outbox', where: 'eventId = ?', whereArgs: [eventId]);
  }

  Future<void> incrementOutboxRetry(String eventId) async {
    final db = await database;
    await db.rawUpdate(
      'UPDATE event_outbox SET retryCount = retryCount + 1 WHERE eventId = ?',
      [eventId],
    );
  }
}
