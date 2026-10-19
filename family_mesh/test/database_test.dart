import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/database/models/node_model.dart';
import 'package:family_mesh/core/database/models/group_model.dart';
import 'package:family_mesh/core/database/models/message_model.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Pruebas de Base de Datos y CRDT (Fase 1)', () {
    late Database db;
    late DatabaseService dbService;
    late HlcClock clock;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      clock = HlcClock(localNodeId: 'test_node_hub');
    });

    tearDown(() async {
      await db.close();
    });

    test('HLC genera timestamps crecientes y mantiene causalidad', () {
      final hlc1 = clock.now();
      final hlc2 = clock.now();

      expect(hlc1.compareTo(hlc2), lessThan(0));
      expect(hlc1.isBefore(hlc2), isTrue);

      final remoteHlc = Hlc(
        millis: hlc2.millis + 1000,
        counter: 5,
        nodeId: 'remote_node',
      );
      final adjusted = clock.receive(remoteHlc);
      expect(adjusted.compareTo(remoteHlc), greaterThan(0));
    });

    test('CRUD y Fusión CRDT de Nodos (FamilyNode)', () async {
      final hlc1 = clock.now();
      final node = FamilyNode(
        id: 'node_child_1',
        name: 'Hijo 1 (Nokia 3310)',
        role: NodeRole.childDumbphone,
        model: 'Nokia 3310',
        capabilities: ['sms'],
        phone: '+34600123456',
        isApproved: true,
        updatedAtHlc: hlc1.pack(),
      );

      await dbService.upsertNode(node);

      final retrieved = await dbService.getNodeById('node_child_1');
      expect(retrieved, isNotNull);
      expect(retrieved!.name, 'Hijo 1 (Nokia 3310)');
      expect(retrieved.capabilities, contains('sms'));

      // Verificar que el cortafuegos de lista blanca funciona con número normalizado
      final isAllowed = await dbService.isSenderApproved('600-123-456');
      expect(isAllowed, isTrue);

      final isUnknownAllowed = await dbService.isSenderApproved('+34999999999');
      expect(isUnknownAllowed, isFalse);

      // Fusión CRDT: versión obsoleta debe ignorarse
      final olderHlc = Hlc(millis: hlc1.millis - 1000, counter: 0, nodeId: 'old');
      final obsoleteNode = node.copyWith(
        name: 'Nombre Obsoleto',
        updatedAtHlc: olderHlc.pack(),
      );
      final mergedOld = await dbService.mergeNode(obsoleteNode);
      expect(mergedOld, isFalse);
      expect((await dbService.getNodeById('node_child_1'))!.name, 'Hijo 1 (Nokia 3310)');

      // Fusión CRDT: versión más reciente debe ganar
      final newerHlc = clock.now();
      final updatedNode = node.copyWith(
        name: 'Hijo 1 (Nokia 3310 Actualizado)',
        updatedAtHlc: newerHlc.pack(),
      );
      final mergedNew = await dbService.mergeNode(updatedNode);
      expect(mergedNew, isTrue);
      expect((await dbService.getNodeById('node_child_1'))!.name, 'Hijo 1 (Nokia 3310 Actualizado)');
    });

    test('CRUD de Grupos y búsqueda por código corto (shortCode)', () async {
      final hlc = clock.now();
      final group = FamilyGroup(
        id: 'group_home',
        name: 'Casa',
        memberNodeIds: ['node_hub', 'node_parent_1', 'node_child_1'],
        shortCode: '1',
        updatedAtHlc: hlc.pack(),
      );

      await dbService.upsertGroup(group);

      final foundByCode = await dbService.findGroupByShortCode('1');
      expect(foundByCode, isNotNull);
      expect(foundByCode!.id, 'group_home');

      final foundByName = await dbService.findGroupByShortCode('casa');
      expect(foundByName, isNotNull);
      expect(foundByName!.id, 'group_home');
    });

    test('Gestión de Mensajes y Ventana de Contexto SMS', () async {
      final hlcMsg1 = clock.now();
      final msg = FamilyMessage(
        id: 'msg_001',
        groupId: 'group_home',
        senderId: 'node_parent_1',
        text: '¿A qué hora llegas a casa?',
        timestampHlc: hlcMsg1.pack(),
        deliveryStatus: MessageDeliveryStatus.pending,
      );

      await dbService.insertMessage(msg);

      final messages = await dbService.getMessagesForGroup('group_home');
      expect(messages.length, 1);
      expect(messages.first.text, '¿A qué hora llegas a casa?');

      // Actualizar estado de entrega
      await dbService.updateMessageStatus('msg_001', MessageDeliveryStatus.sentSms);
      final updatedMsg = await dbService.getMessageById('msg_001');
      expect(updatedMsg!.deliveryStatus, MessageDeliveryStatus.sentSms);

      // Actualizar ventana de contexto para el niño
      final hlcContext = clock.now();
      await dbService.updateSmsContext(
        childPhone: '+34600123456',
        childNodeId: 'node_child_1',
        groupId: 'group_home',
        senderId: 'node_parent_1',
        updatedAtHlc: hlcContext.pack(),
      );

      final context = await dbService.getSmsContextForPhone('+34600123456');
      expect(context, isNotNull);
      expect(context!.lastGroupId, 'group_home');
      expect(context.lastSenderId, 'node_parent_1');
    });
  });
}
