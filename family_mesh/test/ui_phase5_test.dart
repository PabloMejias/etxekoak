import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/database/models/group_model.dart';
import 'package:family_mesh/core/database/models/message_model.dart';
import 'package:family_mesh/core/database/models/node_model.dart';
import 'package:family_mesh/core/native_bridge/native_sms_bridge.dart';
import 'package:family_mesh/features/child_kiosk/child_kiosk_screen.dart';
import 'package:family_mesh/features/home_hub/home_hub_screen.dart';
import 'package:family_mesh/features/parent_chat/parent_chat_screen.dart';

class MockNativeBridgeForUi extends NativeSmsBridge {
  MockNativeBridgeForUi() : super.custom();

  bool kioskEnabled = false;

  @override
  Future<bool> enableKioskMode() async => kioskEnabled = true;

  @override
  Future<bool> disableKioskMode() async {
    kioskEnabled = false;
    return true;
  }

  bool serviceRunning = false;
  int sentSmsCount = 0;

  @override
  Future<bool> isHomeHubServiceRunning() async => serviceRunning;

  @override
  Future<bool> startHomeHubService() async {
    serviceRunning = true;
    return true;
  }

  @override
  Future<bool> stopHomeHubService() async {
    serviceRunning = false;
    return true;
  }

  @override
  Future<bool> hasSmsCapability() async => true;

  @override
  Future<bool> isIgnoringBatteryOptimizations() async => true;

  @override
  Future<SmsSendResult> sendSms({
    required String phoneNumber,
    required String messageText,
  }) async {
    sentSmsCount++;
    return const SmsSendResult(success: true, partsCount: 1);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Fase 5: Interfaz de Padres (ParentChatScreen - Paso 5.2)', () {
    late Database db;
    late DatabaseService dbService;
    late HlcClock clock;
    late MockNativeBridgeForUi mockBridge;
    late FamilyNode nokiaChild;
    late FamilyNode kioskChild;
    late FamilyGroup groupCasa;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      clock = HlcClock(localNodeId: 'test_parent_carlos');
      mockBridge = MockNativeBridgeForUi();

      final hlc = clock.now().pack();
      // 1. Hijo con dumbphone
      nokiaChild = FamilyNode(
        id: 'node_lucas',
        name: 'Lucas (Nokia 3310)',
        role: NodeRole.childDumbphone,
        model: 'Nokia 3310',
        capabilities: ['sms'],
        phone: '+34600111222',
        isApproved: true,
        updatedAtHlc: hlc,
      );
      // 2. Hijo con Kiosco
      kioskChild = FamilyNode(
        id: 'node_mateo',
        name: 'Mateo (Kiosco)',
        role: NodeRole.childKiosk,
        model: 'Pixel 4a',
        capabilities: ['kiosk', 'ble'],
        phone: '+34600333444',
        isApproved: true,
        updatedAtHlc: hlc,
      );
      // 3. Grupo Familiar Casa
      groupCasa = FamilyGroup(
        id: 'group_casa',
        name: 'Casa',
        memberNodeIds: [nokiaChild.id, kioskChild.id, 'test_parent_carlos'],
        shortCode: '1',
        updatedAtHlc: hlc,
      );

      await dbService.upsertNode(nokiaChild);
      await dbService.upsertNode(kioskChild);
      await dbService.upsertGroup(groupCasa);
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets('ParentChatScreen renderiza chats, grupos y badges (Wi-Fi y SMS)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ParentChatScreen(
            dbService: dbService,
            nativeBridge: mockBridge,
            clock: clock,
            localParentId: 'test_parent_carlos',
            localParentName: 'Carlos',
            initialGroups: [groupCasa],
            initialNodes: [nokiaChild, kioskChild],
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verificar títulos de pestañas
      expect(find.text('Chats Familiares'), findsOneWidget);
      expect(find.text('Lista Blanca / Permisos'), findsOneWidget);

      // Verificar grupo Casa
      expect(find.text('Casa'), findsOneWidget);

      // Verificar badges visuales de los hijos (Paso 5.2)
      expect(find.text('Lucas (Nokia 3310)'), findsOneWidget);
      expect(find.text('🔵 Modo SMS (Nokia)'), findsOneWidget);
      expect(find.text('Mateo (Kiosco)'), findsOneWidget);
      expect(find.text('🟢 Wi-Fi'), findsOneWidget);
    });

    testWidgets('ParentChatScreen pestaña Lista Blanca permite alternar autorizaciones', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ParentChatScreen(
            dbService: dbService,
            nativeBridge: mockBridge,
            clock: clock,
            localParentId: 'test_parent_carlos',
            localParentName: 'Carlos',
            initialGroups: [groupCasa],
            initialNodes: [nokiaChild, kioskChild],
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Cambiar a la pestaña de Lista Blanca
      await tester.tap(find.text('Lista Blanca / Permisos'));
      await tester.pumpAndSettle();

      // Verificar encabezado explicativo del cortafuegos
      expect(find.text('Cortafuegos y Filtro de Lista Blanca'), findsOneWidget);

      // Verificar switches de autorización
      final switchFinder = find.byType(Switch);
      expect(switchFinder, findsWidgets);
    });
  });

  group('Fase 5: Interfaz Servidor de Casa (HomeHubScreen - Paso 5.3)', () {
    late Database db;
    late DatabaseService dbService;
    late MockNativeBridgeForUi mockBridge;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      mockBridge = MockNativeBridgeForUi();
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets('HomeHubScreen fondo negro OLED, métricas verdes y código QR', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: HomeHubScreen(
            dbService: dbService,
            nativeBridge: mockBridge,
            port: 8765,
            initialRunning: true,
            initialHasSim: true,
            initialNodesCount: 3,
            initialMessagesCount: 15,
            initialLocalIp: '192.168.1.50',
            pairingData: 'familymesh://pair?hub=h&ip=192.168.1.50&port=8765&k=${'x' * 43}',
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verificar fondo negro para protección OLED
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, Colors.black);

      // Verificar métricas de salud en pantalla
      expect(find.text('Nodos'), findsOneWidget);
      expect(find.text('Mensajes'), findsOneWidget);
      expect(find.text('SIM Activa'), findsOneWidget);
      expect(find.text('Wi-Fi'), findsOneWidget);

      // Verificar indicador de Portal Micro-Web
      expect(find.text('Portal Micro-Web KaiOS Activo'), findsOneWidget);

      // Verificar presencia del código QR
      expect(find.byType(QrImageView), findsOneWidget);
    });
  });

  group('Fase 5: Modo Kiosco Infantil (ChildKioskScreen - Paso 5.4)', () {
    late Database db;
    late DatabaseService dbService;
    late HlcClock clock;
    late MockNativeBridgeForUi mockBridge;
    late FamilyNode parentNode;
    late FamilyGroup group;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      clock = HlcClock(localNodeId: 'node_child_kiosk');
      mockBridge = MockNativeBridgeForUi();

      // Crear grupo y nodo padre
      parentNode = FamilyNode(
        id: 'node_papa',
        name: 'Papá',
        role: NodeRole.parent,
        model: 'Pixel 7',
        capabilities: ['sms', 'ble'],
        phone: '+34600999888',
        isApproved: true,
        updatedAtHlc: clock.now().pack(),
      );
      group = FamilyGroup(
        id: 'group_familia',
        name: 'Familia',
        memberNodeIds: [parentNode.id, 'node_child_kiosk'],
        shortCode: '1',
        updatedAtHlc: clock.now().pack(),
      );

      await dbService.upsertNode(parentNode);
      await dbService.upsertGroup(group);
    });

    tearDown(() async {
      await db.close();
    });

    testWidgets('ChildKioskScreen renderiza 3 botones gigantes y estado de red', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ChildKioskScreen(
            dbService: dbService,
            nativeBridge: mockBridge,
            clock: clock,
            childName: 'Lucas',
            childPhone: '+34600123456',
            parentalPin: '1234',
            initialGroups: [group],
            initialFamilyNodes: [parentNode],
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Saludo e indicador de red
      expect(find.text('¡Hola, Lucas!'), findsOneWidget);
      expect(find.text('🟢 En Casa (Wi-Fi)'), findsOneWidget);

      // Los 3 botones gigantes requeridos por PLAN_MAESTRO
      expect(find.text('Chat Familiar'), findsOneWidget);
      expect(find.text('Llamar a Familia'), findsOneWidget);
      expect(find.text('Cámara'), findsOneWidget);

      // Tocar "Llamar a Familia" abre la hoja de llamadas autorizadas
      await tester.tap(find.text('Llamar a Familia'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Papá'), findsOneWidget);
      expect(find.text('+34600999888'), findsOneWidget);
      expect(find.text('Llamar'), findsOneWidget);
    });

    testWidgets('ChildKioskScreen botón de candado exige PIN parental', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ChildKioskScreen(
            dbService: dbService,
            nativeBridge: mockBridge,
            clock: clock,
            childName: 'Lucas',
            parentalPin: '1234',
            initialGroups: [group],
            initialFamilyNodes: [parentNode],
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Tocar candado para solicitar salida
      await tester.tap(find.byIcon(Icons.lock_outline_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Control Parental'), findsOneWidget);
      expect(find.text('Desbloquear'), findsOneWidget);

      // Ingresar PIN incorrecto
      await tester.enterText(find.byType(TextField), '9999');
      await tester.tap(find.text('Desbloquear'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('PIN incorrecto'), findsOneWidget);

      // Ingresar PIN correcto
      await tester.enterText(find.byType(TextField), '1234');
      await tester.tap(find.text('Desbloquear'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Diálogo cerrado exitosamente
      expect(find.text('Control Parental'), findsNothing);
    });

    testWidgets('ChildKioskScreen abre Chat Familiar y envía mensaje y SOS', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ChildKioskScreen(
            dbService: dbService,
            nativeBridge: mockBridge,
            clock: clock,
            childName: 'Lucas',
            childPhone: '+34600123456',
            parentalPin: '1234',
            initialGroups: [group],
            initialFamilyNodes: [parentNode],
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Abrir Chat Familiar
      await tester.tap(find.text('Chat Familiar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Verificar vista de chat
      expect(find.text('Chat Familiar • Lucas'), findsOneWidget);
      expect(find.text('Ya salgo 👍'), findsOneWidget);
      expect(find.text('SOS'), findsOneWidget);

      // Tocar un chip de respuesta rápida
      await tester.tap(find.text('Ya salgo 👍'));
      await tester.pump();

      List<FamilyMessage> msgs = [];
      await tester.runAsync(() async {
        await Future.delayed(const Duration(milliseconds: 200));
        msgs = await dbService.getMessagesForGroup('group_familia');
      });

      expect(msgs.any((m) => m.text == 'Ya salgo 👍'), isTrue);
      await tester.pumpAndSettle();

      // Probar botón de alerta SOS de emergencia
      await tester.tap(find.text('SOS'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('¿Enviar Alerta SOS?'), findsOneWidget);
      expect(find.text('SÍ, ENVIAR SOS'), findsOneWidget);

      await tester.tap(find.text('SÍ, ENVIAR SOS'));
      await tester.pump();

      await tester.runAsync(() async {
        await Future.delayed(const Duration(milliseconds: 200));
        msgs = await dbService.getMessagesForGroup('group_familia');
      });

      expect(msgs.any((m) => m.text.contains('🚨 SOS')), isTrue);
      await tester.pumpAndSettle();
    });
  });
}
