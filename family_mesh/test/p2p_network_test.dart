import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/database/models/group_model.dart';
import 'package:family_mesh/core/database/models/message_model.dart';
import 'package:family_mesh/core/database/models/node_model.dart';
import 'package:family_mesh/core/security/frame_cipher.dart';
import 'package:family_mesh/core/p2p_network/hub_server.dart';
import 'package:family_mesh/core/p2p_network/network_models.dart';
import 'package:family_mesh/core/p2p_network/p2p_client.dart';
import 'package:family_mesh/core/p2p_network/sms_gateway_arbiter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Fase 3: Árbitro de Pasarela SMS (SmsGatewayArbiter)', () {
    late SmsGatewayArbiter arbiter;

    setUp(() {
      // Usar timeout corto (100ms) para pruebas unitarias deterministas
      arbiter = SmsGatewayArbiter(failoverTimeout: const Duration(milliseconds: 100));
    });

    tearDown(() {
      arbiter.dispose();
    });

    test('Prioridad de elección: Home Hub enchufado tiene preferencia sobre móviles de padres', () {
      final parentNode = SimCandidateNode(
        nodeId: 'parent_android',
        name: 'Android Papa',
        hasSim: true,
        isOnline: true,
        isHomeHub: false,
        batteryPercent: 90,
      );

      final hubNode = SimCandidateNode(
        nodeId: 'home_hub_android',
        name: 'Servidor Casa',
        hasSim: true,
        isOnline: true,
        isHomeHub: true,
        batteryPercent: 100,
      );

      arbiter.registerOrUpdateNode(parentNode);
      arbiter.registerOrUpdateNode(hubNode);

      final primary = arbiter.getPrimaryDispatcher();
      expect(primary, isNotNull);
      expect(primary!.nodeId, equals('home_hub_android'));
      expect(hubNode.priorityScore, greaterThan(parentNode.priorityScore));
    });

    test('Despacho directo y confirmación ACK inmediata sin duplicados', () async {
      final hubNode = SimCandidateNode(
        nodeId: 'node_hub',
        name: 'Hub Casa',
        hasSim: true,
        isOnline: true,
        isHomeHub: true,
      );
      arbiter.registerOrUpdateNode(hubNode);

      final ticket = await arbiter.dispatchSms(
        targetPhone: '+34600111222',
        messageText: '[Casa] Mama: Hola',
        requestingNodeId: 'node_iphone',
      );

      expect(ticket.status, equals(SmsDispatchStatus.assigned));
      expect(ticket.assignedNodeId, equals('node_hub'));
      expect(ticket.retryCount, equals(0));

      // Simular confirmación ACK
      arbiter.confirmSmsSent(ticket.ticketId, reportingNodeId: 'node_hub');

      expect(ticket.status, equals(SmsDispatchStatus.sent));
      expect(ticket.completedAt, isNotNull);
      expect(ticket.errorMessage, isNull);
    });

    test('Conmutación por error (Failover): Si el nodo asignado no responde, reasigna en timeout', () async {
      final nodeA = SimCandidateNode(
        nodeId: 'node_a',
        name: 'Móvil A',
        hasSim: true,
        isOnline: true,
        isHomeHub: true,
      );
      final nodeB = SimCandidateNode(
        nodeId: 'node_b',
        name: 'Móvil B',
        hasSim: true,
        isOnline: true,
        isHomeHub: false,
        batteryPercent: 80,
      );

      arbiter.registerOrUpdateNode(nodeA);
      arbiter.registerOrUpdateNode(nodeB);

      final ticket = await arbiter.dispatchSms(
        targetPhone: '+34600111222',
        messageText: 'Mensaje urgente',
        requestingNodeId: 'node_parent',
      );

      expect(ticket.assignedNodeId, equals('node_a'));

      // Esperar a que expire el temporizador de failover (100ms)
      await Future.delayed(const Duration(milliseconds: 150));

      // Debe haber cambiado automáticamente a node_b
      expect(ticket.assignedNodeId, equals('node_b'));
      expect(ticket.retryCount, equals(1));
      expect(ticket.status, equals(SmsDispatchStatus.assigned));

      // Confirmar ahora con node_b
      arbiter.confirmSmsSent(ticket.ticketId, reportingNodeId: 'node_b');
      expect(ticket.status, equals(SmsDispatchStatus.sent));
    });

    test('Cola Offline: Si no hay nodos con SIM, encola y despacha cuando uno se conecta', () async {
      final ticket = await arbiter.dispatchSms(
        targetPhone: '+34600111222',
        messageText: 'Mensaje para cuando haya red',
        requestingNodeId: 'node_iphone',
      );

      expect(ticket.status, equals(SmsDispatchStatus.pending));
      expect(ticket.assignedNodeId, isNull);

      // Ahora se conecta un móvil Android con SIM
      final newlyConnected = SimCandidateNode(
        nodeId: 'node_mama',
        name: 'Android Mamá',
        hasSim: true,
        isOnline: true,
      );
      arbiter.registerOrUpdateNode(newlyConnected);

      // El árbitro debe procesar la cola y asignárselo
      expect(ticket.status, equals(SmsDispatchStatus.assigned));
      expect(ticket.assignedNodeId, equals('node_mama'));
    });
  });

  group('Fase 3: Árbitro SMS - aceptación en dos fases y sin bucles', () {
    late SmsGatewayArbiter arbiter;

    setUp(() {
      arbiter = SmsGatewayArbiter(
        failoverTimeout: const Duration(milliseconds: 100),
        completionTimeout: const Duration(milliseconds: 300),
      );
    });

    tearDown(() => arbiter.dispose());

    SimCandidateNode node(String id, {bool hub = false}) =>
        SimCandidateNode(nodeId: id, name: id, hasSim: true, isOnline: true, isHomeHub: hub);

    test('Una vez aceptado, el timeout NO reasigna el SMS (evita duplicados)', () async {
      arbiter.registerOrUpdateNode(node('a', hub: true));
      arbiter.registerOrUpdateNode(node('b'));
      final ticket = await arbiter.dispatchSms(targetPhone: '+34600', messageText: 'x', requestingNodeId: 'p');
      arbiter.confirmSmsAccepted(ticket.ticketId, reportingNodeId: 'a');

      await Future.delayed(const Duration(milliseconds: 200));
      expect(ticket.assignedNodeId, 'a');
      expect(ticket.status, SmsDispatchStatus.accepted);

      // Sin confirmación final: se marca fallido pero tampoco se reintenta en "b"
      await Future.delayed(const Duration(milliseconds: 200));
      expect(ticket.status, SmsDispatchStatus.failed);
      expect(ticket.assignedNodeId, 'a');
    });

    test('Fallo explícito reasigna solo a nodos que no lo han intentado y termina', () async {
      final attempts = <String>[];
      arbiter.setSenderCallback((nodeId, ticket) async {
        attempts.add(nodeId);
        // Cada nodo informa de un fallo seguro (no salió el SMS)
        scheduleMicrotask(() => arbiter.reportSmsFailed(ticket.ticketId, 'sin saldo', reportingNodeId: nodeId));
        return true;
      });
      arbiter.registerOrUpdateNode(node('hub', hub: true));
      arbiter.registerOrUpdateNode(node('mama'));
      arbiter.registerOrUpdateNode(node('papa'));

      final ticket = await arbiter.dispatchSms(targetPhone: '+34600', messageText: 'x', requestingNodeId: 'p');
      await Future.delayed(const Duration(milliseconds: 50));

      expect(attempts.toSet().length, 3, reason: 'cada nodo se intenta una sola vez');
      expect(attempts.length, 3, reason: 'sin bucle infinito');
      expect(ticket.status, SmsDispatchStatus.failed);
    });

    test('Resultado incierto (el SMS pudo salir) no se reintenta en otro nodo', () async {
      arbiter.registerOrUpdateNode(node('a', hub: true));
      arbiter.registerOrUpdateNode(node('b'));
      final ticket = await arbiter.dispatchSms(targetPhone: '+34600', messageText: 'x', requestingNodeId: 'p');
      arbiter.reportSmsFailed(ticket.ticketId, 'timeout del módem', reportingNodeId: 'a', retryable: false);
      expect(ticket.status, SmsDispatchStatus.failed);
      expect(ticket.assignedNodeId, 'a');
    });

    test('Un ACK de un nodo que no es el asignado se ignora', () async {
      arbiter.registerOrUpdateNode(node('a', hub: true));
      final ticket = await arbiter.dispatchSms(targetPhone: '+34600', messageText: 'x', requestingNodeId: 'p');
      arbiter.confirmSmsSent(ticket.ticketId, reportingNodeId: 'intruso');
      expect(ticket.status, isNot(SmsDispatchStatus.sent));
    });

    test('La cola offline se persiste y se restaura tras reiniciar', () async {
      List<SmsDispatchTicket> saved = [];
      arbiter.setOfflineQueuePersister((q) async => saved = q);
      await arbiter.dispatchSms(targetPhone: '+34600', messageText: 'pendiente', requestingNodeId: 'p');
      expect(saved.length, 1);

      final restarted = SmsGatewayArbiter();
      restarted.restoreOfflineQueue(saved.map((t) => SmsDispatchTicket.fromJson(t.toJson())).toList());
      restarted.registerOrUpdateNode(node('hub', hub: true));
      expect(restarted.allTickets.single.assignedNodeId, 'hub');
      restarted.dispose();
    });
  });

  group('Fase 3: Protocolo P2P y HubServer Local (cifrado y autenticado)', () {
    const secret = 'clave-familiar-de-prueba-con-mas-de-32-caracteres';
    late Database hubDb;
    late DatabaseService hubDbService;
    late HubServer hubServer;
    late HlcClock hubClock;
    var testPort = 8800;
    final clientDbs = <Database>[];
    final clients = <P2PClient>[];

    Future<DatabaseService> newClientDb() async {
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await DatabaseService.createSchema(db);
      clientDbs.add(db);
      return DatabaseService.withDatabase(db);
    }

    Future<P2PClient> newClient(String id, {String? key = secret, DatabaseService? db}) async {
      final client = P2PClient(
        localNodeId: id,
        localName: 'Móvil $id',
        familySecret: key,
        autoReconnect: false,
        dbService: db ?? await newClientDb(),
      );
      clients.add(client);
      return client;
    }

    setUp(() async {
      testPort++;
      hubDb = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await DatabaseService.createSchema(hubDb);
      hubDbService = DatabaseService.withDatabase(hubDb);
      hubClock = HlcClock(localNodeId: 'test_hub');
      await hubDbService.upsertGroup(FamilyGroup(
        id: 'group_casa',
        name: 'Casa',
        shortCode: '1',
        memberNodeIds: const ['papa', 'mama', 'nokia_lucas'],
        updatedAtHlc: hubClock.now().pack(),
      ));
      await hubDbService.upsertNode(FamilyNode(
        id: 'nokia_lucas',
        name: 'Lucas',
        role: NodeRole.childDumbphone,
        model: 'Nokia 3310',
        capabilities: const ['sms'],
        phone: '+34600123456',
        updatedAtHlc: hubClock.now().pack(),
      ));
      hubServer = HubServer(
        port: testPort,
        hubNodeId: 'test_hub',
        hubName: 'Hub de Prueba',
        hasSim: false,
        familySecret: secret,
        dbService: hubDbService,
        clock: hubClock,
      );
      expect(await hubServer.start(), isTrue);
    });

    tearDown(() async {
      for (final c in clients) {
        c.dispose();
      }
      clients.clear();
      await hubServer.stop();
      await hubDb.close();
      for (final db in clientDbs) {
        await db.close();
      }
      clientDbs.clear();
    });

    test('P2PEnvelope serializa y deserializa correctamente', () {
      final envelope = P2PEnvelope(
        type: P2PMessageType.chatMessage,
        senderNodeId: 'sender_123',
        targetNodeId: 'target_456',
        payload: {'text': 'Hola familia', 'priority': 'normal'},
      );
      final decoded = P2PEnvelope.tryDecode(envelope.encode());
      expect(decoded, isNotNull);
      expect(decoded!.type, P2PMessageType.chatMessage);
      expect(decoded.senderNodeId, 'sender_123');
      expect(decoded.targetNodeId, 'target_456');
      expect(decoded.payload['text'], 'Hola familia');
    });

    test('Móvil emparejado (con la clave del QR) completa el handshake y queda registrado', () async {
      final client = await newClient('papa');
      final connected = await client.connectLocalWebSocket('127.0.0.1', port: testPort);
      expect(connected, isTrue);
      expect(client.isConnected, isTrue);
      expect(client.activeTransport, P2PTransportMode.localWebSocket);
      expect(client.hubNodeId, 'test_hub');
      expect(hubServer.connectedClientsCount, 1);

      final registered = await hubDbService.getNodeById('papa');
      expect(registered, isNotNull);
      expect(registered!.isApproved, isTrue);
    });

    test('Sin clave familiar o con clave incorrecta el Hub rechaza la conexión', () async {
      final noKey = await newClient('intruso_1', key: null);
      expect(await noKey.connectLocalWebSocket('127.0.0.1', port: testPort), isFalse);

      final wrongKey = await newClient('intruso_2', key: 'otra-clave-que-no-es-la-de-la-familia-123');
      expect(await wrongKey.connectLocalWebSocket('127.0.0.1', port: testPort), isFalse);

      expect(hubServer.connectedClientsCount, 0);
      expect(await hubDbService.getNodeById('intruso_1'), isNull);
      expect(await hubDbService.getNodeById('intruso_2'), isNull);
    });

    test('Ninguna trama se procesa antes del handshake (antes se podía pedir SMS o leer todo)', () async {
      final ws = await WebSocket.connect('ws://127.0.0.1:$testPort/ws');
      final cipher = FrameCipher(secret);
      final first = Completer<P2PEnvelope?>();
      ws.listen((data) async {
        if (!first.isCompleted) first.complete(await cipher.open(data as String));
      });
      ws.add(await cipher.seal(P2PEnvelope(
        type: P2PMessageType.smsDispatch,
        senderNodeId: 'atacante',
        payload: {'target_phone': '+34905000000', 'message_text': 'premium'},
      )));
      final reply = await first.future.timeout(const Duration(seconds: 3));
      expect(reply!.type, P2PMessageType.error);
      expect(reply.payload['code'], 'HANDSHAKE_REQUIRED');
      await ws.done;
      expect(hubServer.arbiter.allTickets, isEmpty);
    });

    test('Mensaje de un padre llega al Hub, se retransmite al otro padre y genera SMS al Nokia', () async {
      final papa = await newClient('papa');
      final mamaDb = await newClientDb();
      final mama = await newClient('mama', db: mamaDb);
      expect(await papa.connectLocalWebSocket('127.0.0.1', port: testPort), isTrue);
      expect(await mama.connectLocalWebSocket('127.0.0.1', port: testPort), isTrue);

      final received = mama.incomingMessages.firstWhere((m) => m.id == 'msg_p2p_1');
      final clock = HlcClock(localNodeId: 'papa');
      final sent = await papa.sendMessage(FamilyMessage(
        id: 'msg_p2p_1',
        groupId: 'group_casa',
        senderId: 'papa',
        text: 'Hola desde el iPhone',
        timestampHlc: clock.now().pack(),
      ));
      expect(sent, isTrue);

      final atMama = await received.timeout(const Duration(seconds: 3));
      expect(atMama.text, 'Hola desde el iPhone');
      expect(await hubDbService.getMessageById('msg_p2p_1'), isNotNull);
      expect(await mamaDb.getMessageById('msg_p2p_1'), isNotNull);

      // El Hub (sin SIM) encola el SMS para el Nokia hasta que haya un móvil con SIM
      final tickets = hubServer.arbiter.allTickets;
      expect(tickets.single.targetPhone, '+34600123456');
      expect(tickets.single.messageText, '[Casa] Movil papa: Hola desde el iPhone');
    });

    test('Un padre no puede suplantar a otro nodo (senderId falso se descarta)', () async {
      final papa = await newClient('papa');
      expect(await papa.connectLocalWebSocket('127.0.0.1', port: testPort), isTrue);
      await papa.sendMessage(FamilyMessage(
        id: 'msg_falso',
        groupId: 'group_casa',
        senderId: 'mama',
        text: 'Soy mamá (mentira)',
        timestampHlc: HlcClock(localNodeId: 'papa').now().pack(),
      ));
      await Future.delayed(const Duration(milliseconds: 300));
      expect(await hubDbService.getMessageById('msg_falso'), isNull);
    });

    test('Mensajes escritos sin conexión se suben al Hub al conectar', () async {
      final papaDb = await newClientDb();
      final papa = await newClient('papa', db: papaDb);
      final clock = HlcClock(localNodeId: 'papa');
      expect(
        await papa.sendMessage(FamilyMessage(
          id: 'msg_offline',
          groupId: 'group_casa',
          senderId: 'papa',
          text: 'Escrito en el metro',
          timestampHlc: clock.now().pack(),
        )),
        isFalse,
      );

      expect(await papa.connectLocalWebSocket('127.0.0.1', port: testPort), isTrue);
      await Future.delayed(const Duration(milliseconds: 400));
      expect((await hubDbService.getMessageById('msg_offline'))?.text, 'Escrito en el metro');
    });

    test('La sincronización trae mensajes antiguos creados en otros nodos y el directorio', () async {
      // Mensaje con HLC MUY antiguo que llega al Hub después (p. ej. desde el Nokia)
      await hubDbService.insertMessage(FamilyMessage(
        id: 'msg_viejo',
        groupId: 'group_casa',
        senderId: 'nokia_lucas',
        text: 'Llegue',
        timestampHlc: const Hlc(millis: 1000, counter: 0, nodeId: 'x').pack(),
      ));
      final papaDb = await newClientDb();
      // El cliente ya tiene un mensaje propio más reciente (antes eso le hacía saltarse el viejo)
      await papaDb.insertMessage(FamilyMessage(
        id: 'msg_local',
        groupId: 'group_casa',
        senderId: 'papa',
        text: 'nuevo',
        timestampHlc: HlcClock(localNodeId: 'papa').now().pack(),
      ));
      final papa = await newClient('papa', db: papaDb);
      expect(await papa.connectLocalWebSocket('127.0.0.1', port: testPort), isTrue);
      await Future.delayed(const Duration(milliseconds: 400));

      expect(await papaDb.getMessageById('msg_viejo'), isNotNull);
      expect(await papaDb.getNodeById('nokia_lucas'), isNotNull);
      expect(await papaDb.getGroupById('group_casa'), isNotNull);
    });

    test('Petición de SMS a un número ajeno a la familia se ignora', () async {
      final papa = await newClient('papa');
      expect(await papa.connectLocalWebSocket('127.0.0.1', port: testPort), isTrue);
      final cipher = FrameCipher(secret);
      final ws = await WebSocket.connect('ws://127.0.0.1:$testPort/ws');
      ws.listen((_) {});
      ws.add(await cipher.seal(P2PEnvelope(
        type: P2PMessageType.handshake,
        senderNodeId: 'tio',
        payload: {'name': 'Tío'},
      )));
      await Future.delayed(const Duration(milliseconds: 200));
      ws.add(await cipher.seal(P2PEnvelope(
        type: P2PMessageType.smsDispatch,
        senderNodeId: 'tio',
        payload: {'target_phone': '+34905000000', 'message_text': 'premium'},
      )));
      await Future.delayed(const Duration(milliseconds: 300));
      expect(hubServer.arbiter.allTickets.where((t) => t.targetPhone == '+34905000000'), isEmpty);
      await ws.close();
    });

    test('SOS de un SMS del Nokia llega a todos los padres conectados', () async {
      final papa = await newClient('papa');
      expect(await papa.connectLocalWebSocket('127.0.0.1', port: testPort), isTrue);
      final alert = papa.sosAlerts.first;

      final result = await hubServer.ingestIncomingSms(senderPhone: '600123456', body: 'SOS');
      expect(result.isSos, isTrue);
      expect(await alert.timeout(const Duration(seconds: 3)), contains('Lucas'));
    });
  });
}
