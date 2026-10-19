import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/database/models/message_model.dart';
import 'package:family_mesh/core/p2p_network/network_models.dart';
import 'package:family_mesh/core/runtime/family_identity.dart';
import 'package:family_mesh/core/security/frame_cipher.dart';
import 'package:family_mesh/core/security/security_service.dart';

/// Pruebas de regresión de los fallos detectados en la revisión del PLAN_MAESTRO
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<DatabaseService> freshDb() async {
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await DatabaseService.createSchema(db);
    return DatabaseService.withDatabase(db);
  }

  FamilyMessage msg(String id, Hlc hlc, {String group = 'g'}) => FamilyMessage(
        id: id,
        groupId: group,
        senderId: 'n',
        text: id,
        timestampHlc: hlc.pack(),
      );

  group('PIN parental con PBKDF2', () {
    test('Hash con salt aleatorio: el mismo PIN da hashes distintos y ambos verifican', () {
      final a = SecurityService.hashPinSecure('2580', iterations: 1000);
      final b = SecurityService.hashPinSecure('2580', iterations: 1000);
      expect(a, startsWith(r'pbkdf2_sha256$1000$'));
      expect(a, isNot(b));
      expect(SecurityService.verifyPin(enteredPin: '2580', storedPinOrHash: a), isTrue);
      expect(SecurityService.verifyPin(enteredPin: '2581', storedPinOrHash: a), isFalse);
    });

    test('PBKDF2-HMAC-SHA256 coincide con el vector de prueba RFC 7914', () {
      final out = SecurityService.pbkdf2Sha256('passwd'.codeUnits, 'salt'.codeUnits, 1, 64);
      final hex = out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      expect(hex.substring(0, 32), '55ac046e56e3089fec1691c22544b605');
    });

    test('Sigue verificando hashes SHA-256 antiguos (compatibilidad)', () {
      final legacy = SecurityService.hashPin('4321');
      expect(SecurityService.verifyPin(enteredPin: '4321', storedPinOrHash: legacy), isTrue);
    });
  });

  group('Cifrado de tramas P2P (AES-256-GCM)', () {
    final envelope = P2PEnvelope(
      type: P2PMessageType.chatMessage,
      senderNodeId: 'papa',
      payload: {'texto': 'Hola familia'},
    );

    test('Con la clave familiar se descifra; el contenido no viaja en claro', () async {
      final cipher = FrameCipher('clave-familiar-1234567890-abcdefghij');
      final sealed = await cipher.seal(envelope);
      expect(sealed.contains('Hola familia'), isFalse);
      expect(FrameCipher.isSealedFrame(sealed), isTrue);
      final opened = await cipher.open(sealed);
      expect(opened!.payload['texto'], 'Hola familia');
    });

    test('Clave incorrecta o trama manipulada -> null', () async {
      final sealed = await FrameCipher('clave-A-1234567890-abcdefghijklmnop').seal(envelope);
      expect(await FrameCipher('clave-B-1234567890-abcdefghijklmnop').open(sealed), isNull);
      final tampered = sealed.replaceFirst(RegExp(r'"c":"(.)'), '"c":"Z');
      expect(await FrameCipher('clave-A-1234567890-abcdefghijklmnop').open(tampered), isNull);
    });

    test('ReplayGuard rechaza tramas repetidas o muy antiguas', () {
      final guard = ReplayGuard(maxSkew: const Duration(minutes: 1));
      expect(guard.accept(envelope), isTrue);
      expect(guard.accept(envelope), isFalse);
      final old = P2PEnvelope(
        type: P2PMessageType.ping,
        senderNodeId: 'x',
        timestamp: DateTime.now().millisecondsSinceEpoch - 5 * 60 * 1000,
      );
      expect(guard.accept(old), isFalse);
    });

    test('El token del portal web depende del nodo y de la clave', () {
      final a = SecurityService.webAccessToken(nodeId: 'lucas', secretKey: 'k1');
      expect(a.length, 12);
      expect(a, isNot(SecurityService.webAccessToken(nodeId: 'ana', secretKey: 'k1')));
      expect(a, isNot(SecurityService.webAccessToken(nodeId: 'lucas', secretKey: 'k2')));
    });
  });

  group('HLC y base de datos', () {
    test('El orden de texto del HLC coincide con el orden causal (contador 10 > 2)', () {
      final h2 = const Hlc(millis: 1700000000000, counter: 2, nodeId: 'a').pack();
      final h10 = const Hlc(millis: 1700000000000, counter: 10, nodeId: 'a').pack();
      expect(h10.compareTo(h2), greaterThan(0));
      expect(Hlc.parse(h10).counter, 10);
    });

    test('getMessagesForGroup devuelve los ÚLTIMOS mensajes en orden cronológico', () async {
      final db = await freshDb();
      for (var i = 0; i < 60; i++) {
        await db.insertMessage(msg('m$i', Hlc(millis: 1000 + i, counter: 0, nodeId: 'n')));
      }
      final last = await db.getMessagesForGroup('g', limit: 50);
      expect(last.length, 50);
      expect(last.first.id, 'm10');
      expect(last.last.id, 'm59');
    });

    test('Cambio de estado crea nueva versión LWW y se propaga a otro nodo', () async {
      final a = await freshDb();
      final b = await freshDb();
      final original = msg('m1', Hlc(millis: DateTime.now().millisecondsSinceEpoch, counter: 0, nodeId: 'n'));
      await a.insertMessage(original);
      await b.mergeMessage(original);

      await a.updateMessageStatus('m1', MessageDeliveryStatus.sentSms, nodeId: 'hub');
      final updated = (await a.getMessageById('m1'))!;
      expect(await b.mergeMessage(updated), isTrue);
      expect((await b.getMessageById('m1'))!.deliveryStatus, MessageDeliveryStatus.sentSms);
      // Reaplicar la misma versión es idempotente
      expect(await b.mergeMessage(updated), isFalse);
    });

    test('Cursor de sincronización por secuencia con paginación', () async {
      final db = await freshDb();
      for (var i = 0; i < 5; i++) {
        await db.insertMessage(msg('s$i', Hlc(millis: 5000 - i, counter: 0, nodeId: 'n')));
      }
      final page1 = await db.getMessagesSinceSeq(0, limit: 3);
      expect(page1.messages.map((m) => m.id), ['s0', 's1', 's2']);
      expect(page1.hasMore, isTrue);
      final page2 = await db.getMessagesSinceSeq(page1.maxSeq, limit: 3);
      expect(page2.messages.map((m) => m.id), ['s3', 's4']);
      expect(page2.hasMore, isFalse);
    });

    test('Migración v1 -> v2 conserva los mensajes y reempaqueta el HLC', () async {
      final raw = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await raw.execute('''
        CREATE TABLE nodes (id TEXT PRIMARY KEY, name TEXT NOT NULL, role TEXT NOT NULL, model TEXT NOT NULL,
          capabilities TEXT NOT NULL, phone TEXT NOT NULL, mac_address TEXT, is_approved INTEGER NOT NULL DEFAULT 1,
          updated_at_hlc TEXT NOT NULL);
      ''');
      await raw.execute('''
        CREATE TABLE groups (id TEXT PRIMARY KEY, name TEXT NOT NULL, member_node_ids TEXT NOT NULL,
          short_code TEXT, updated_at_hlc TEXT NOT NULL);
      ''');
      await raw.execute('''
        CREATE TABLE messages (id TEXT PRIMARY KEY, group_id TEXT NOT NULL, sender_id TEXT NOT NULL,
          text TEXT NOT NULL, attachment_path TEXT, timestamp_hlc TEXT NOT NULL, delivery_status TEXT NOT NULL,
          is_deleted INTEGER NOT NULL DEFAULT 0, raw_sms_origin TEXT);
      ''');
      await raw.execute('''
        CREATE TABLE sms_context_window (child_phone TEXT PRIMARY KEY, child_node_id TEXT NOT NULL,
          last_group_id TEXT NOT NULL, last_sender_id TEXT NOT NULL, last_message_timestamp INTEGER NOT NULL,
          updated_at_hlc TEXT NOT NULL);
      ''');
      await raw.insert('messages', {
        'id': 'old',
        'group_id': 'g',
        'sender_id': 'n',
        'text': 'hola',
        'timestamp_hlc': '1700000000000:3:n',
        'delivery_status': 'pending',
      });

      await DatabaseService.migrateToV2(raw);
      final db = DatabaseService.withDatabase(raw);
      final migrated = (await db.getMessageById('old'))!;
      expect(migrated.timestampHlc, const Hlc(millis: 1700000000000, counter: 3, nodeId: 'n').pack());
      expect((await db.getMessagesSinceSeq(0)).messages.single.id, 'old');
    });
  });

  group('Emparejamiento por QR', () {
    test('El QR del Hub se genera y se interpreta de ida y vuelta', () {
      final payload = PairingPayload(
        hubId: 'node_hub',
        hubName: 'Casa',
        ip: '192.168.1.39',
        port: 8765,
        familySecret: SecurityService.generateFamilySecret(),
        remoteAddress: '100.121.147.45',
      );
      final parsed = PairingPayload.tryParse(payload.toUri())!;
      expect(parsed.ip, '192.168.1.39');
      expect(parsed.familySecret, payload.familySecret);
      expect(parsed.remoteAddress, '100.121.147.45');
    });

    test('Rechaza códigos que no son de FamilyMesh o sin clave suficiente', () {
      expect(PairingPayload.tryParse('https://example.com'), isNull);
      expect(PairingPayload.tryParse('familymesh://pair?ip=1.2.3.4&hub=h&k=corta'), isNull);
    });
  });
}
