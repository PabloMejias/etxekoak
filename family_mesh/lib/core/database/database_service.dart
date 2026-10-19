import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'hlc.dart';
import 'models/group_model.dart';
import 'models/message_model.dart';
import 'models/node_model.dart';
import 'models/sms_context_window_model.dart';

/// Servicio principal de Base de Datos local SQLite con soporte para sincronización CRDT
class DatabaseService {
  static final DatabaseService _instance = DatabaseService._internal();
  factory DatabaseService() => _instance;
  DatabaseService._internal();

  /// Instancia independiente sobre una base de datos concreta (pruebas con varios
  /// nodos en el mismo proceso: Hub y cliente con bases de datos separadas)
  @visibleForTesting
  DatabaseService.withDatabase(Database db) : _db = db;

  Database? _db;

  /// Obtiene o inicializa la instancia de la base de datos
  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    _db = await _initDatabase();
    return _db!;
  }

  /// Permite inyectar una base de datos específica (útil para pruebas unitarias)
  void setDatabaseForTesting(Database? db) {
    _db = db;
  }

  /// Versión actual del esquema SQLite
  static const int schemaVersion = 2;

  Future<Database> _openAt(String path) {
    return openDatabase(
      path,
      version: schemaVersion,
      onCreate: (db, version) async {
        await createSchema(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await migrateToV2(db);
        }
      },
    );
  }

  Future<Database> _initDatabase() async {
    // Si estamos en entorno de testing FFI, usar base de datos en memoria directamente
    // evitando timeouts de MethodChannel/path_provider en tests headless
    try {
      if (databaseFactory.runtimeType.toString().toLowerCase().contains('ffi')) {
        return await _openAt(inMemoryDatabasePath);
      }
    } catch (_) {}

    try {
      final docsDir = await getApplicationDocumentsDirectory()
          .timeout(const Duration(milliseconds: 1000));
      final dbPath = p.join(docsDir.path, 'family_mesh.db');

      return await _openAt(dbPath);
    } catch (_) {
      // Fallback seguro en memoria para entornos de pruebas automáticas
      return await _openAt(inMemoryDatabasePath);
    }
  }

  /// Crea las tablas e índices necesarios para FamilyMesh
  static Future<void> createSchema(DatabaseExecutor db) async {
    // 1. Tabla Nodes (dispositivos de la familia)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS nodes (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        role TEXT NOT NULL,
        model TEXT NOT NULL,
        capabilities TEXT NOT NULL,
        phone TEXT NOT NULL,
        mac_address TEXT,
        is_approved INTEGER NOT NULL DEFAULT 1,
        updated_at_hlc TEXT NOT NULL
      );
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_nodes_phone ON nodes(phone);');

    // 2. Tabla Groups (grupos familiares)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS groups (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        member_node_ids TEXT NOT NULL,
        short_code TEXT,
        updated_at_hlc TEXT NOT NULL
      );
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_groups_short_code ON groups(short_code);');

    // 3. Tabla Messages (mensajes de chat)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS messages (
        id TEXT PRIMARY KEY,
        group_id TEXT NOT NULL,
        sender_id TEXT NOT NULL,
        text TEXT NOT NULL,
        attachment_path TEXT,
        timestamp_hlc TEXT NOT NULL,
        updated_at_hlc TEXT,
        delivery_status TEXT NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        raw_sms_origin TEXT,
        local_seq INTEGER NOT NULL DEFAULT 0
      );
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_group ON messages(group_id, timestamp_hlc);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_sender ON messages(sender_id);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_seq ON messages(local_seq);');

    // 4. Tabla SmsContextWindow (ventana de contexto implícito para SMS de dumbphones)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sms_context_window (
        child_phone TEXT PRIMARY KEY,
        child_node_id TEXT NOT NULL,
        last_group_id TEXT NOT NULL,
        last_sender_id TEXT NOT NULL,
        last_message_timestamp INTEGER NOT NULL,
        updated_at_hlc TEXT NOT NULL
      );
    ''');

    await _createSyncTables(db);
  }

  static Future<void> _createSyncTables(DatabaseExecutor db) async {
    // 5. Estado de sincronización (cursores por Hub, último envío, etc.)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_state (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');

    // 6. Cola persistente de SMS pendientes (sobrevive a reinicios del Hub)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sms_outbox (
        ticket_id TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
  }

  /// Migración v1 -> v2: versión LWW por mensaje, secuencia local de sincronización,
  /// HLC con relleno de ceros y tablas de sincronización/cola SMS.
  static Future<void> migrateToV2(DatabaseExecutor db) async {
    await db.execute('ALTER TABLE messages ADD COLUMN updated_at_hlc TEXT;');
    await db.execute('ALTER TABLE messages ADD COLUMN local_seq INTEGER NOT NULL DEFAULT 0;');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_seq ON messages(local_seq);');
    await _createSyncTables(db);

    String repack(String raw) {
      try {
        return Hlc.parse(raw).pack();
      } catch (_) {
        return raw;
      }
    }

    // Reempaquetar los HLC antiguos (sin relleno) y asignar secuencia local
    final msgs = await db.query('messages', columns: ['id', 'timestamp_hlc'], orderBy: 'rowid ASC');
    var seq = 0;
    for (final row in msgs) {
      seq++;
      final packed = repack(row['timestamp_hlc'] as String);
      await db.update(
        'messages',
        {'timestamp_hlc': packed, 'updated_at_hlc': packed, 'local_seq': seq},
        where: 'id = ?',
        whereArgs: [row['id']],
      );
    }
    for (final table in ['nodes', 'groups']) {
      final rows = await db.query(table, columns: ['id', 'updated_at_hlc']);
      for (final row in rows) {
        await db.update(
          table,
          {'updated_at_hlc': repack(row['updated_at_hlc'] as String)},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
    }
    final ctxRows = await db.query('sms_context_window', columns: ['child_phone', 'updated_at_hlc']);
    for (final row in ctxRows) {
      await db.update(
        'sms_context_window',
        {'updated_at_hlc': repack(row['updated_at_hlc'] as String)},
        where: 'child_phone = ?',
        whereArgs: [row['child_phone']],
      );
    }
  }

  // ===========================================================================
  // MÉTODOS CRDT (FUSIÓN LWW - LAST WRITE WINS USANDO HLC)
  // ===========================================================================

  /// Fusión CRDT para un nodo: Si existe, prevalece la versión con mayor HLC
  Future<bool> mergeNode(FamilyNode incoming) async {
    final db = await database;
    final existing = await getNodeById(incoming.id);

    if (existing == null) {
      await db.insert('nodes', incoming.toMap());
      return true;
    }

    final incomingHlc = Hlc.parse(incoming.updatedAtHlc);
    final existingHlc = Hlc.parse(existing.updatedAtHlc);

    if (incomingHlc.compareTo(existingHlc) > 0) {
      await db.update(
        'nodes',
        incoming.toMap(),
        where: 'id = ?',
        whereArgs: [incoming.id],
      );
      return true;
    }
    return false;
  }

  /// Fusión CRDT para un grupo familiar
  Future<bool> mergeGroup(FamilyGroup incoming) async {
    final db = await database;
    final existing = await getGroupById(incoming.id);

    if (existing == null) {
      await db.insert('groups', incoming.toMap());
      return true;
    }

    final incomingHlc = Hlc.parse(incoming.updatedAtHlc);
    final existingHlc = Hlc.parse(existing.updatedAtHlc);

    if (incomingHlc.compareTo(existingHlc) > 0) {
      await db.update(
        'groups',
        incoming.toMap(),
        where: 'id = ?',
        whereArgs: [incoming.id],
      );
      return true;
    }
    return false;
  }

  /// Siguiente número de secuencia local (cursor de sincronización).
  /// Debe llamarse dentro de una transacción para evitar números repetidos.
  static Future<int> _nextSeq(DatabaseExecutor txn) async {
    final res = await txn.rawQuery('SELECT COALESCE(MAX(local_seq), 0) + 1 AS next FROM messages');
    return (res.first['next'] as int?) ?? 1;
  }

  static Future<void> _writeMessage(DatabaseExecutor txn, FamilyMessage message) async {
    final row = message.toMap()..['local_seq'] = await _nextSeq(txn);
    await txn.insert('messages', row, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Fusión CRDT para un mensaje (LWW sobre la versión `updated_at_hlc`).
  /// Devuelve `true` solo si el mensaje es nuevo o más reciente que el local.
  Future<bool> mergeMessage(FamilyMessage incoming) async {
    final db = await database;
    return db.transaction((txn) async {
      final res = await txn.query('messages', where: 'id = ?', whereArgs: [incoming.id], limit: 1);
      if (res.isNotEmpty) {
        final existing = FamilyMessage.fromMap(res.first);
        if (Hlc.parse(incoming.versionHlc).compareTo(Hlc.parse(existing.versionHlc)) <= 0) {
          return false;
        }
      }
      await _writeMessage(txn, incoming);
      return true;
    });
  }

  /// Fusión CRDT por lotes para mensajes
  Future<int> mergeMessages(List<FamilyMessage> messages) async {
    int updatedCount = 0;
    for (final msg in messages) {
      final updated = await mergeMessage(msg);
      if (updated) updatedCount++;
    }
    return updatedCount;
  }

  /// Fusión CRDT para la ventana de contexto SMS
  Future<bool> mergeContextWindow(SmsContextWindow incoming) async {
    final db = await database;
    final existing = await getSmsContextForPhone(incoming.childPhone);

    if (existing == null) {
      await db.insert(
        'sms_context_window',
        incoming.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final incomingHlc = Hlc.parse(incoming.updatedAtHlc);
    final existingHlc = Hlc.parse(existing.updatedAtHlc);

    if (incomingHlc.compareTo(existingHlc) > 0) {
      await db.update(
        'sms_context_window',
        incoming.toMap(),
        where: 'child_phone = ?',
        whereArgs: [incoming.childPhone],
      );
      return true;
    }
    return false;
  }

  // ===========================================================================
  // OPERACIONES DE NODOS (DISPOSITIVOS)
  // ===========================================================================

  Future<void> upsertNode(FamilyNode node) async {
    await mergeNode(node);
  }

  Future<FamilyNode?> getNodeById(String id) async {
    final db = await database;
    final res = await db.query(
      'nodes',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (res.isEmpty) return null;
    return FamilyNode.fromMap(res.first);
  }

  Future<List<FamilyNode>> getAllNodes() async {
    final db = await database;
    final res = await db.query('nodes', orderBy: 'name ASC');
    return res.map((m) => FamilyNode.fromMap(m)).toList();
  }

  /// Busca un nodo por número de teléfono normalizando posibles prefijos y espacios
  Future<FamilyNode?> findNodeByPhone(String rawPhone) async {
    final nodes = await getAllNodes();

    for (final node in nodes) {
      if (arePhoneNumbersMatching(node.phone, rawPhone)) {
        return node;
      }
    }
    return null;
  }

  /// Cortafuegos de lista blanca: verifica si el remitente está autorizado en la red familiar
  Future<bool> isSenderApproved(String rawPhone) async {
    final node = await findNodeByPhone(rawPhone);
    if (node == null) return false;
    return node.isApproved;
  }

  // ===========================================================================
  // OPERACIONES DE GRUPOS
  // ===========================================================================

  Future<void> upsertGroup(FamilyGroup group) async {
    await mergeGroup(group);
  }

  Future<FamilyGroup?> getGroupById(String id) async {
    final db = await database;
    final res = await db.query(
      'groups',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (res.isEmpty) return null;
    return FamilyGroup.fromMap(res.first);
  }

  Future<List<FamilyGroup>> getAllGroups() async {
    final db = await database;
    final res = await db.query('groups', orderBy: 'name ASC');
    return res.map((m) => FamilyGroup.fromMap(m)).toList();
  }

  /// Encuentra un grupo por código de acceso corto (ej. "1", "c", "casa")
  Future<FamilyGroup?> findGroupByShortCode(String shortCode) async {
    final cleanCode = shortCode.toLowerCase().trim();
    if (cleanCode.isEmpty) return null;

    final db = await database;
    final res = await db.query(
      'groups',
      where: 'LOWER(short_code) = ?',
      whereArgs: [cleanCode],
      limit: 1,
    );
    if (res.isNotEmpty) {
      return FamilyGroup.fromMap(res.first);
    }

    // Si no encuentra por código corto, buscar si coincide con el nombre del grupo
    final all = await getAllGroups();
    for (final g in all) {
      if (g.name.toLowerCase().trim() == cleanCode) {
        return g;
      }
    }
    return null;
  }

  // ===========================================================================
  // OPERACIONES DE MENSAJES
  // ===========================================================================

  Future<void> insertMessage(FamilyMessage message) async {
    final db = await database;
    await db.transaction((txn) => _writeMessage(txn, message));
  }

  Future<FamilyMessage?> getMessageById(String id) async {
    final db = await database;
    final res = await db.query(
      'messages',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (res.isEmpty) return null;
    return FamilyMessage.fromMap(res.first);
  }

  /// Obtiene los últimos [limit] mensajes de un grupo, en orden cronológico
  Future<List<FamilyMessage>> getMessagesForGroup(
    String groupId, {
    int limit = 50,
  }) async {
    final db = await database;
    final res = await db.query(
      'messages',
      where: 'group_id = ? AND is_deleted = 0',
      whereArgs: [groupId],
      orderBy: 'timestamp_hlc DESC',
      limit: limit,
    );
    return res.map((m) => FamilyMessage.fromMap(m)).toList().reversed.toList();
  }

  /// Actualiza el estado de entrega de un mensaje creando una nueva versión LWW
  /// para que el cambio se propague al resto de nodos en la siguiente sincronización.
  Future<void> updateMessageStatus(
    String messageId,
    String newStatus, {
    String nodeId = 'local',
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final res = await txn.query('messages', where: 'id = ?', whereArgs: [messageId], limit: 1);
      if (res.isEmpty) return;
      final existing = FamilyMessage.fromMap(res.first);
      final updated = existing.copyWith(
        deliveryStatus: newStatus,
        updatedAtHlc: Hlc.bump(existing.versionHlc, nodeId).pack(),
      );
      await _writeMessage(txn, updated);
    });
  }

  /// Devuelve los mensajes pendientes de enviar
  Future<List<FamilyMessage>> getPendingMessages() async {
    final db = await database;
    final res = await db.query(
      'messages',
      where: 'delivery_status = ? AND is_deleted = 0',
      whereArgs: [MessageDeliveryStatus.pending],
      orderBy: 'timestamp_hlc ASC',
    );
    return res.map((m) => FamilyMessage.fromMap(m)).toList();
  }

  /// Cuenta total de mensajes registrados
  Future<int> getMessagesCount() async {
    final db = await database;
    final count = Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM messages'),
    );
    return count ?? 0;
  }

  /// Obtiene los mensajes registrados con un HLC posterior al especificado (para sincronización P2P)
  Future<List<FamilyMessage>> getMessagesSinceHlc(String? sinceHlc, {int limit = 100}) async {
    final db = await database;
    if (sinceHlc == null || sinceHlc.isEmpty) {
      final res = await db.query(
        'messages',
        orderBy: 'timestamp_hlc ASC',
        limit: limit,
      );
      return res.map((m) => FamilyMessage.fromMap(m)).toList();
    }
    final res = await db.query(
      'messages',
      where: 'timestamp_hlc > ?',
      whereArgs: [sinceHlc],
      orderBy: 'timestamp_hlc ASC',
      limit: limit,
    );
    return res.map((m) => FamilyMessage.fromMap(m)).toList();
  }

  /// Página de sincronización basada en la secuencia local del nodo que responde.
  /// A diferencia del HLC, la secuencia local es monótona en el orden de llegada,
  /// así que no se pierden mensajes creados offline con HLC antiguos.
  Future<SyncPage> getMessagesSinceSeq(int sinceSeq, {int limit = 200, String? senderId}) async {
    final db = await database;
    final where = StringBuffer('local_seq > ?');
    final args = <Object>[sinceSeq];
    if (senderId != null) {
      where.write(' AND sender_id = ?');
      args.add(senderId);
    }
    final res = await db.query(
      'messages',
      where: where.toString(),
      whereArgs: args,
      orderBy: 'local_seq ASC',
      limit: limit + 1,
    );
    final hasMore = res.length > limit;
    final rows = hasMore ? res.sublist(0, limit) : res;
    final maxSeq = rows.isEmpty ? sinceSeq : rows.last['local_seq'] as int;
    return SyncPage(
      messages: rows.map((m) => FamilyMessage.fromMap(m)).toList(),
      maxSeq: maxSeq,
      hasMore: hasMore,
    );
  }

  /// Obtiene la marca de tiempo HLC más reciente en la base de datos
  Future<String?> getLatestHlcTimestamp() async {
    final db = await database;
    final res = await db.query(
      'messages',
      columns: ['timestamp_hlc'],
      orderBy: 'timestamp_hlc DESC',
      limit: 1,
    );
    if (res.isNotEmpty) {
      return res.first['timestamp_hlc'] as String?;
    }
    return null;
  }

  // ===========================================================================
  // VENTANA DE CONTEXTO SMS (IMPLICIT ROUTING)
  // ===========================================================================

  Future<SmsContextWindow?> getSmsContextForPhone(String rawPhone) async {
    final normalized = normalizePhoneNumber(rawPhone);
    final db = await database;
    final res = await db.query(
      'sms_context_window',
      where: 'child_phone = ?',
      whereArgs: [normalized],
      limit: 1,
    );
    if (res.isEmpty) return null;
    return SmsContextWindow.fromMap(res.first);
  }

  /// Actualiza la ventana de contexto cuando se envía un SMS a un niño
  Future<void> updateSmsContext({
    required String childPhone,
    required String childNodeId,
    required String groupId,
    required String senderId,
    required String updatedAtHlc,
  }) async {
    final normalized = normalizePhoneNumber(childPhone);
    final context = SmsContextWindow(
      childPhone: normalized,
      childNodeId: childNodeId,
      lastGroupId: groupId,
      lastSenderId: senderId,
      lastMessageTimestamp: DateTime.now().millisecondsSinceEpoch,
      updatedAtHlc: updatedAtHlc,
    );
    await mergeContextWindow(context);
  }

  /// Utilidad para normalizar números telefónicos (eliminar espacios, guiones y uniformar)
  static String normalizePhoneNumber(String phone) {
    String clean = phone.replaceAll(RegExp(r'[\s\-\(\)]'), '');
    if (clean.startsWith('00')) {
      clean = '+${clean.substring(2)}';
    }
    return clean;
  }

  /// Extrae solo los dígitos de un número para comparaciones flexibles
  static String cleanDigits(String phone) {
    return phone.replaceAll(RegExp(r'[^\d]'), '');
  }

  /// Compara dos números telefónicos permitiendo coincidencias con o sin prefijo de país (+34, 0034, etc.)
  static bool arePhoneNumbersMatching(String phoneA, String phoneB) {
    final a = cleanDigits(phoneA);
    final b = cleanDigits(phoneB);
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    if (a.endsWith(b) || b.endsWith(a)) {
      final minLen = a.length < b.length ? a.length : b.length;
      if (minLen >= 8) return true;
    }
    return false;
  }

  // ===========================================================================
  // ESTADO DE SINCRONIZACIÓN Y COLA SMS PERSISTENTE
  // ===========================================================================

  Future<String?> getSyncValue(String key) async {
    final db = await database;
    final res = await db.query('sync_state', where: 'key = ?', whereArgs: [key], limit: 1);
    return res.isEmpty ? null : res.first['value'] as String;
  }

  Future<void> setSyncValue(String key, String value) async {
    final db = await database;
    await db.insert(
      'sync_state',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Reemplaza la cola persistente de SMS pendientes
  Future<void> replaceSmsOutbox(List<Map<String, dynamic>> tickets) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('sms_outbox');
      for (final t in tickets) {
        await txn.insert('sms_outbox', {
          'ticket_id': t['ticket_id'],
          'payload': jsonEncode(t),
          'created_at': t['created_at'] ?? DateTime.now().millisecondsSinceEpoch,
        });
      }
    });
  }

  Future<List<Map<String, dynamic>>> loadSmsOutbox() async {
    final db = await database;
    final res = await db.query('sms_outbox', orderBy: 'created_at ASC');
    return res
        .map((r) => Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map))
        .toList();
  }

  /// Grupos a los que pertenece un nodo
  Future<List<FamilyGroup>> getGroupsForNode(String nodeId) async {
    final all = await getAllGroups();
    return all.where((g) => g.memberNodeIds.contains(nodeId)).toList();
  }

  /// Cierra la base de datos
  Future<void> close() async {
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }
}

/// Página de mensajes devuelta por la sincronización incremental
class SyncPage {
  final List<FamilyMessage> messages;
  final int maxSeq;
  final bool hasMore;

  const SyncPage({required this.messages, required this.maxSeq, required this.hasMore});
}
