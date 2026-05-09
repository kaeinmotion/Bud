import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../state/chat_state.dart';

/// Lightweight summary used in the history list — no message array.
class ConversationSummary {
  final String id;
  final String title;
  final String? preview; // first user message, shown as subtitle
  final String? modelId;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int msgCount;

  const ConversationSummary({
    required this.id,
    required this.title,
    this.preview,
    this.modelId,
    required this.createdAt,
    required this.updatedAt,
    required this.msgCount,
  });

  factory ConversationSummary.fromRow(Map<String, dynamic> r) =>
      ConversationSummary(
        id: r['id'] as String,
        title: r['title'] as String,
        preview: r['preview'] as String?,
        modelId: r['model_id'] as String?,
        createdAt:
            DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
        updatedAt:
            DateTime.fromMillisecondsSinceEpoch(r['updated_at'] as int),
        msgCount: r['msg_count'] as int,
      );
}

class ConversationStore {
  static Database? _db;

  static Future<Database> get _database async {
    _db ??= await _open();
    return _db!;
  }

  static Future<Database> _open() async {
    final dir = await getDatabasesPath();
    return openDatabase(
      p.join(dir, 'bud_conversations.db'),
      version: 3,
      onCreate: _create,
      onUpgrade: _upgrade,
      onOpen: (db) async {
        // WAL mode: concurrent reads while writing, faster overall.
        await db.rawQuery('PRAGMA journal_mode=WAL');
        // NORMAL sync is safe with WAL and ~2× faster than FULL.
        await db.execute('PRAGMA synchronous=NORMAL');
        // 10 MB page cache in memory.
        await db.execute('PRAGMA cache_size=-10000');
        // Keep temp tables in memory.
        await db.execute('PRAGMA temp_store=MEMORY');
        // Enforce FK cascade deletes.
        await db.execute('PRAGMA foreign_keys=ON');
      },
    );
  }

  static Future<void> _create(Database db, int _) async {
    await db.execute('''
      CREATE TABLE conversations(
        id              TEXT    PRIMARY KEY,
        title           TEXT    NOT NULL,
        preview         TEXT,
        model_id        TEXT,
        msg_count       INTEGER NOT NULL DEFAULT 0,
        rolling_summary TEXT,
        summary_seq     INTEGER NOT NULL DEFAULT 0,
        created_at      INTEGER NOT NULL,
        updated_at      INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE messages(
        id      TEXT    PRIMARY KEY,
        conv_id TEXT    NOT NULL,
        role    TEXT    NOT NULL,
        content TEXT    NOT NULL,
        seq     INTEGER NOT NULL,
        FOREIGN KEY(conv_id) REFERENCES conversations(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
        'CREATE INDEX idx_msg_conv ON messages(conv_id, seq)');
    await db.execute(
        'CREATE INDEX idx_conv_time ON conversations(updated_at DESC)');
  }

  static Future<void> _upgrade(Database db, int oldV, int newV) async {
    if (oldV < 2) {
      // Add preview + msg_count columns and backfill from messages.
      await db.execute('ALTER TABLE conversations ADD COLUMN preview TEXT');
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN msg_count INTEGER NOT NULL DEFAULT 0');
      final convs = await db.query('conversations', columns: ['id']);
      for (final row in convs) {
        final id = row['id'] as String;
        final first = await db.query('messages',
            where: "conv_id = ? AND role = 'user'",
            whereArgs: [id],
            orderBy: 'seq ASC',
            limit: 1);
        final count = Sqflite.firstIntValue(await db.rawQuery(
                'SELECT COUNT(*) FROM messages WHERE conv_id = ?',
                [id])) ??
            0;
        await db.update(
          'conversations',
          {
            'preview':
                first.isNotEmpty ? first.first['content'] : null,
            'msg_count': count,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    }
    if (oldV < 3) {
      // rolling_summary holds the LLM-generated summary of messages that
      // fell out of the prompt window. summary_seq tracks the highest msg seq
      // already folded into it so we don't double-summarize.
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN rolling_summary TEXT');
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN summary_seq INTEGER NOT NULL DEFAULT 0');
    }
  }

  /// Read just the rolling summary + summary_seq for one conversation.
  static Future<({String? summary, int summarySeq})> loadSummaryState(
      String convId) async {
    final db = await _database;
    final rows = await db.query(
      'conversations',
      columns: ['rolling_summary', 'summary_seq'],
      where: 'id = ?',
      whereArgs: [convId],
      limit: 1,
    );
    if (rows.isEmpty) return (summary: null, summarySeq: 0);
    return (
      summary: rows.first['rolling_summary'] as String?,
      summarySeq: (rows.first['summary_seq'] as int?) ?? 0,
    );
  }

  /// Persist a fresh rolling summary. No-op if the conversation row doesn't
  /// exist yet — the next appendMessages call will create it.
  static Future<void> saveSummary({
    required String convId,
    required String summary,
    required int summarySeq,
  }) async {
    final db = await _database;
    await db.update(
      'conversations',
      {
        'rolling_summary': summary,
        'summary_seq': summarySeq,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [convId],
    );
  }

  // ── One-time migration from old JSON flat file ────────────────────────

  static Future<void> init() async {
    final db = await _database;
    final existing = await db.query('conversations', limit: 1);
    if (existing.isNotEmpty) return;
    await _migrateFromJson();
  }

  static Future<void> _migrateFromJson() async {
    try {
      final support = await getApplicationSupportDirectory();
      final file =
          File(p.join(support.path, 'Bud', 'chat_history.json'));
      if (!await file.exists()) return;

      final list = jsonDecode(await file.readAsString()) as List;
      for (final raw in list) {
        final m = Map<String, dynamic>.from(raw as Map);
        final id = m['id'] as String;
        final msgs = (m['messages'] as List)
            .cast<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final firstUser = msgs
            .where((e) => e['role'] == 'user')
            .map((e) => e['content'] as String)
            .firstOrNull;

        await _appendMessages(
          id: id,
          messages: msgs
              .map((e) => ChatMessage(
                    role: MessageRole.values.byName(e['role'] as String),
                    content: e['content'] as String,
                  ))
              .toList(),
          startSeq: 0,
          title: m['title'] as String,
          preview: firstUser,
          modelId: m['modelId'] as String?,
          createdAt: DateTime.parse(m['createdAt'] as String),
        );
      }
    } catch (_) {}
  }

  // ── Public API ────────────────────────────────────────────────────────

  /// Fast startup load — no messages, summaries only.
  static Future<List<ConversationSummary>> loadSummaries() async {
    final db = await _database;
    final rows =
        await db.query('conversations', orderBy: 'updated_at DESC');
    return rows.map(ConversationSummary.fromRow).toList();
  }

  /// On-demand message load for a single conversation.
  static Future<List<ChatMessage>> loadMessages(String convId) async {
    final db = await _database;
    final rows = await db.query(
      'messages',
      where: 'conv_id = ?',
      whereArgs: [convId],
      orderBy: 'seq ASC',
    );
    return rows
        .map((r) => ChatMessage(
              role: MessageRole.values.byName(r['role'] as String),
              content: r['content'] as String,
            ))
        .toList();
  }

  /// Incremental save.
  /// When [startSeq] == 0 all existing messages are deleted first (full save).
  /// When [startSeq] > 0 only new messages are appended (O(1) write).
  static Future<void> appendMessages({
    required String id,
    required List<ChatMessage> messages,
    required int startSeq,
    required String title,
    required DateTime createdAt,
    String? preview,
    String? modelId,
  }) => _appendMessages(
        id: id,
        messages: messages,
        startSeq: startSeq,
        title: title,
        preview: preview,
        modelId: modelId,
        createdAt: createdAt,
      );

  static Future<void> _appendMessages({
    required String id,
    required List<ChatMessage> messages,
    required int startSeq,
    required String title,
    required DateTime createdAt,
    String? preview,
    String? modelId,
  }) async {
    if (messages.isEmpty) return;
    final db = await _database;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      // INSERT OR IGNORE then UPDATE — avoids INSERT OR REPLACE which would
      // DELETE the existing row first and CASCADE-wipe all its messages.
      await txn.insert(
        'conversations',
        {
          'id': id,
          'title': title,
          'preview': preview,
          'model_id': modelId,
          'msg_count': startSeq + messages.length,
          'created_at': createdAt.millisecondsSinceEpoch,
          'updated_at': now,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      await txn.update(
        'conversations',
        {
          'title': title,
          'preview': preview,
          'model_id': modelId,
          'msg_count': startSeq + messages.length,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      if (startSeq == 0) {
        // Full save — delete stale rows (e.g. after regenerate).
        await txn.delete('messages',
            where: 'conv_id = ?', whereArgs: [id]);
      }
      for (var i = 0; i < messages.length; i++) {
        final seq = startSeq + i;
        await txn.insert(
          'messages',
          {
            'id': '$id:$seq',
            'conv_id': id,
            'role': messages[i].role.name,
            'content': messages[i].content,
            'seq': seq,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  static Future<void> delete(String id) async {
    final db = await _database;
    await db.delete('conversations', where: 'id = ?', whereArgs: [id]);
    // messages removed via CASCADE
  }
}
