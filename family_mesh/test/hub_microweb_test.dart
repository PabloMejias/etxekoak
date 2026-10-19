import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/database/models/group_model.dart';
import 'package:family_mesh/core/database/models/message_model.dart';
import 'package:family_mesh/core/database/models/node_model.dart';
import 'package:family_mesh/core/p2p_network/hub_server.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    HttpOverrides.global = null; // Permite llamadas HTTP reales al servidor local embebido
  });

  group('Fase 5: Servidor Micro-Web Local (Paso 5.4 / KaiOS)', () {
    late Database db;
    late DatabaseService dbService;
    late HubServer hubServer;
    late HlcClock clock;
    const int testPort = 8798;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      clock = HlcClock(localNodeId: 'test_hub_server');

      final hlc = clock.now().pack();
      final childNode = FamilyNode(
        id: 'child_nokia_3310',
        name: 'Lucas (Nokia)',
        role: NodeRole.childDumbphone,
        model: 'Nokia 3310',
        capabilities: ['sms'],
        phone: '+34600123456',
        isApproved: true,
        updatedAtHlc: hlc,
      );
      final familyGroup = FamilyGroup(
        id: 'group_familia_main',
        name: 'Casa',
        memberNodeIds: ['test_hub_server', childNode.id],
        shortCode: '1',
        updatedAtHlc: hlc,
      );

      await dbService.upsertNode(childNode);
      await dbService.upsertGroup(familyGroup);

      hubServer = HubServer(
        port: testPort,
        hubNodeId: 'test_hub_server',
        hubName: 'Servidor Casa Test',
        hasSim: true,
        dbService: dbService,
        clock: clock,
      );
      await hubServer.start();
    });

    tearDown(() async {
      await hubServer.stop();
      await db.close();
    });

    // Enlace personal del Nokia de Lucas: "n=...&k=..."
    String auth() => hubServer.webAccessPath('child_nokia_3310').substring(2);

    test('Sin enlace personal (token) el portal responde 401', () async {
      final res = await http.get(Uri.parse('http://127.0.0.1:$testPort/'));
      expect(res.statusCode, HttpStatus.unauthorized);
      final chat = await http.get(Uri.parse('http://127.0.0.1:$testPort/chat'));
      expect(chat.statusCode, HttpStatus.unauthorized);
      final forged = await http.get(Uri.parse('http://127.0.0.1:$testPort/sos?n=child_nokia_3310&k=000000000000'));
      expect(forged.statusCode, HttpStatus.unauthorized);
    });

    test('GET / devuelve HTML 2.0 con accesos rápidos numéricos (accesskey 1, 2, 3)', () async {
      final res = await http.get(Uri.parse('http://127.0.0.1:$testPort/?${auth()}'));
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], contains('text/html'));
      expect(res.body, contains('FamilyMesh Home Hub'));
      expect(res.body, contains('accesskey="1"'));
      expect(res.body, contains('accesskey="2"'));
      expect(res.body, contains('accesskey="3"'));
      expect(res.body, contains('Entrar al Chat Familiar'));
    });

    test('GET /chat muestra historial y formulario con accesskey="0"', () async {
      final msg = FamilyMessage(
        id: 'msg_test_01',
        groupId: 'group_familia_main',
        senderId: 'test_hub_server',
        text: 'Hola a todos en la familia',
        timestampHlc: clock.now().pack(),
        deliveryStatus: MessageDeliveryStatus.deliveredP2p,
      );
      await dbService.insertMessage(msg);

      final res = await http.get(Uri.parse('http://127.0.0.1:$testPort/chat?${auth()}'));
      expect(res.statusCode, 200);
      expect(res.body, contains('--- CHAT FAMILIAR ---'));
      expect(res.body, contains('Hola a todos en la familia'));
      expect(res.body, contains('form method="POST" action="/send"'));
      expect(res.body, contains('accesskey="0"'));
    });

    test('POST /send procesa mensaje desde KaiOS, lo almacena en SQLite y confirma', () async {
      final res = await http.post(
        Uri.parse('http://127.0.0.1:$testPort/send'),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: '${auth()}&sender=Suplantador&message=Ya+salgo+del+colegio&group_id=group_familia_main',
      );

      expect(res.statusCode, 200);
      expect(res.body, contains('Mensaje Procesado con Exito'));
      expect(res.body, contains('Ya salgo del colegio'));

      final messages = await dbService.getMessagesForGroup('group_familia_main');
      final sent = messages.firstWhere((m) => m.text == 'Ya salgo del colegio');
      // El remitente es el nodo autenticado, no el nombre escrito en el formulario
      expect(sent.senderId, 'child_nokia_3310');
    });

    test('GET /sos dispara alerta de auxilio de emergencia', () async {
      final res = await http.get(Uri.parse('http://127.0.0.1:$testPort/sos?${auth()}'));
      expect(res.statusCode, 200);
      expect(res.body, contains('ALERTA SOS ENVIADA'));
      // El SOS queda registrado en el chat del grupo del niño
      final messages = await dbService.getMessagesForGroup('group_familia_main');
      expect(messages.any((m) => m.text.contains('EMERGENCIA SOS')), isTrue);
    });
  });
}
