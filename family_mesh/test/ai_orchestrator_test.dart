import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:family_mesh/core/protocol/usms_codec.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:family_mesh/ai_orchestrator/ai_config.dart';
import 'package:family_mesh/ai_orchestrator/bt_tools.dart';
import 'package:family_mesh/ai_orchestrator/agent_service.dart';
import 'package:family_mesh/ai_orchestrator/media_translator.dart';
import 'package:family_mesh/features/onboarding_roundtable/roundtable_screen.dart';
import 'package:family_mesh/core/native_bridge/native_sms_bridge.dart';

/// Mock de NativeSmsBridge para pruebas unitarias de Bluetooth y Aprovisionamiento
class MockNativeSmsBridge extends NativeSmsBridge {
  MockNativeSmsBridge() : super.custom();

  bool shouldObexSucceed = true;
  bool shouldAtSucceed = true;
  int obexCallCount = 0;
  int atCallCount = 0;
  String? lastVcardVersion;
  bool? lastUseCrlf;
  bool Function(String vcardVersion, String macAddress)? obexSuccessPredicate;

  @override
  Future<bool> isBluetoothSupported() async => true;

  @override
  Future<bool> isBluetoothEnabled() async => true;

  @override
  Future<bool> startBluetoothDiscovery() async => true;

  @override
  Future<bool> stopBluetoothDiscovery() async => true;

  @override
  Future<List<Map<String, dynamic>>> getDiscoveredBluetoothDevices() async {
    return [
      {
        'name': 'Nokia 3310',
        'address': '00:11:22:33:44:55',
        'bondState': 12,
        'rssi': -55,
      },
      {
        'name': 'Nokia 8110 4G',
        'address': '11:22:33:44:55:66',
        'bondState': 10,
        'rssi': -60,
      },
      {
        'name': 'iPhone de Mama',
        'address': 'AA:BB:CC:DD:EE:FF',
        'bondState': 12,
        'rssi': -45,
      },
    ];
  }

  @override
  Future<Map<String, dynamic>> inspectBluetoothDeviceCapabilities(String macAddress) async {
    if (macAddress == '00:11:22:33:44:55') {
      return {
        'name': 'Nokia 3310',
        'macAddress': macAddress,
        'hasObexOpp': true,
        'hasSpp': true,
        'uuids': [
          '00001105-0000-1000-8000-00805f9b34fb', // OBEX OPP
          '00001101-0000-1000-8000-00805f9b34fb', // SPP
        ],
      };
    } else if (macAddress == '11:22:33:44:55:66') {
      return {
        'name': 'Nokia 8110 4G',
        'macAddress': macAddress,
        'hasObexOpp': true,
        'hasSpp': false,
        'uuids': ['00001105-0000-1000-8000-00805f9b34fb'],
      };
    } else if (macAddress == 'AA:BB:CC:DD:EE:FF') {
      return {
        'name': 'iPhone de Mama',
        'macAddress': macAddress,
        'hasObexOpp': false,
        'hasSpp': false,
        'uuids': [],
      };
    }
    return {
      'name': 'Dispositivo',
      'macAddress': macAddress,
      'hasObexOpp': false,
      'hasSpp': false,
      'uuids': [],
    };
  }

  @override
  Future<Map<String, dynamic>> injectContactsViaObex({
    required String macAddress,
    String vcardVersion = '2.1',
    bool useCrlf = true,
    String encoding = 'ISO-8859-1',
    required List<Map<String, String>> contacts,
  }) async {
    obexCallCount++;
    lastVcardVersion = vcardVersion;
    lastUseCrlf = useCrlf;

    if (obexSuccessPredicate != null) {
      if (!obexSuccessPredicate!(vcardVersion, macAddress)) {
        return {
          'success': false,
          'responseCode': 208,
          'error': 'Nokia rejected vCard format',
        };
      }
    } else if (!shouldObexSucceed) {
      return {
        'success': false,
        'responseCode': 208, // OBEX error code (e.g., 0xD0 - Forbidden or parse error)
        'error': 'Nokia rejected vCard format',
      };
    }
    return {
      'success': true,
      'bytesSent': 420,
      'contactsCount': contacts.length,
      'responseCode': 160, // OBEX 0xA0 Success
    };
  }

  @override
  Future<Map<String, dynamic>> injectContactsViaAt({
    required String macAddress,
    required List<Map<String, String>> contacts,
  }) async {
    atCallCount++;
    if (!shouldAtSucceed) {
      return {
        'success': false,
        'error': 'AT+CPBW command error',
      };
    }
    return {
      'success': true,
      'manufacturer': 'Nokia',
      'model': '3310',
      'contactsWritten': contacts.length,
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Fase 4: AiConfig (Persistencia y Ajustes de IA)', () {
    test('Configuración por defecto utiliza motor de reglas local', () {
      final config = AiConfig();
      expect(config.provider, equals(AiProvider.localRules));
      expect(config.hasValidCloudCredentials, isTrue); // motor local no requiere API key
    });

    test('Persistencia con SharedPreferences guarda y recupera API Key', () async {
      SharedPreferences.setMockInitialValues({});
      final config = AiConfig(
        provider: AiProvider.gemini,
        apiKey: 'test-api-key-123456',
        model: 'gemini-1.5-flash',
      );
      await config.save();

      final loaded = await AiConfig.load();
      expect(loaded.provider, equals(AiProvider.gemini));
      expect(loaded.apiKey, equals('test-api-key-123456'));
      expect(loaded.model, equals('gemini-1.5-flash'));
      expect(loaded.hasValidCloudCredentials, isTrue);
    });

    test('Ocultamiento de clave sensible en toMap()', () {
      final config = AiConfig(apiKey: 'AIzaSySecretApiKey9999');
      final map = config.toMap();
      expect(map['apiKey'], contains('***9999'));
      expect(map['apiKey'], isNot(contains('AIzaSySecretApiKey9999')));
    });
  });

  group('Fase 4: BtTools (Function Calling y Capacidades Hardware)', () {
    late MockNativeSmsBridge mockBridge;
    late BtTools btTools;

    setUp(() {
      mockBridge = MockNativeSmsBridge();
      btTools = BtTools(nativeBridge: mockBridge);
    });

    test('Esquemas de herramientas contienen las 5 requeridas por PLAN_MAESTRO', () {
      final tools = BtTools.availableTools;
      expect(tools, contains(BtTools.toolScanDevices));
      expect(tools, contains(BtTools.toolInspectCapabilities));
      expect(tools, contains(BtTools.toolInjectObex));
      expect(tools, contains(BtTools.toolInjectAt));
      expect(tools, contains(BtTools.toolAssignRoles));

      final geminiTools = btTools.geminiToolDeclarations;
      expect(geminiTools.length, equals(5));

      final openAiTools = btTools.openAiTools;
      expect(openAiTools.length, equals(5));
    });

    test('Herramienta scan_bluetooth_devices descubre dispositivos mock', () async {
      final result = await btTools.executeTool(
        BtTools.toolScanDevices,
        {'duration_seconds': 1},
      );
      expect(result['success'], isTrue);
      expect(result['count'], equals(3));
      final devices = result['devices'] as List;
      expect(devices.any((d) => d['name'] == 'Nokia 3310'), isTrue);
    });

    test('Herramienta inspect_device_capabilities identifica OBEX y SPP', () async {
      final result = await btTools.executeTool(
        BtTools.toolInspectCapabilities,
        {'mac_address': '00:11:22:33:44:55', 'name': 'Nokia 3310'},
      );
      expect(result['success'], isTrue);
      expect(result['has_obex_opp'], isTrue);
      expect(result['has_spp'], isTrue);
      expect(result['recommended_vcard_version'], equals('2.1'));
      expect(result['recommended_crlf'], isTrue);
    });

    test('Herramienta assign_family_roles clasifica correctamente dumbphones, iPhones y avisa topologia', () async {
      final devices = [
        {'name': 'Nokia 3310', 'mac_address': '00:11:22:33:44:55', 'has_obex_opp': true},
        {'name': 'Nokia 8110 4G', 'mac_address': '11:22:33:44:55:66', 'has_obex_opp': true},
        {'name': 'iPhone de Mama', 'mac_address': 'AA:BB:CC:DD:EE:FF'},
      ];

      final result = await btTools.executeTool(
        BtTools.toolAssignRoles,
        {'devices': devices},
      );

      expect(result['success'], isTrue);
      final assignments = result['assignments'] as List;
      expect(assignments.length, equals(3));

      final nokia3310 = assignments.firstWhere((a) => a['name'] == 'Nokia 3310');
      expect(nokia3310['role'], equals('child_nokia_level1'));
      expect(nokia3310['level'], equals('Nivel 1'));

      final nokia8110 = assignments.firstWhere((a) => a['name'] == 'Nokia 8110 4G');
      expect(nokia8110['role'], equals('child_kaios'));
      expect(nokia8110['level'], equals('Nivel 2'));

      final iphone = assignments.firstWhere((a) => a['name'] == 'iPhone de Mama');
      expect(iphone['role'], equals('parent_ios'));

      // Verifica detección del caso "100% iPhone sin SIM en Home Hub"
      expect(result['warning_100_percent_iphone'], isTrue);
      expect(result['recommendation'], contains('SIM'));
    });
  });

  group('Fase 4: AgentService y Bucle de Auto-Reparación (Self-Healing)', () {
    late MockNativeSmsBridge mockBridge;
    late BtTools btTools;

    setUp(() {
      mockBridge = MockNativeSmsBridge();
      btTools = BtTools(nativeBridge: mockBridge);
    });

    test('Onboarding completa exitosamente con aprovisionamiento directo', () async {
      final agent = AgentService(
        config: AiConfig(provider: AiProvider.localRules),
        tools: btTools,
      );

      final result = await agent.runRoundtableOnboarding(
        familyContacts: [
          {'name': 'Familia', 'phone': '+34600111222'},
        ],
        scanDurationSeconds: 0,
      );

      expect(result.success, isTrue);
      expect(result.discoveredDevices.length, equals(3));
      expect(result.provisionedDevices.isNotEmpty, isTrue);
      expect(agent.eventLogs.any((e) => e.stepName == 'FINALIZADO'), isTrue);
      expect(mockBridge.obexCallCount, greaterThan(0));
    });

    test('Self-Healing: Si OBEX inicial falla, reintenta con vCard 2.1 estricto CRLF', () async {
      final customBridge = MockNativeSmsBridge();
      // Rechaza vCard 3.0 inicial pero acepta vCard 2.1 (reintento de auto-reparación)
      customBridge.obexSuccessPredicate = (version, mac) => version == '2.1';

      final customTools = BtTools(nativeBridge: customBridge);
      final agent = AgentService(
        config: AiConfig(provider: AiProvider.localRules),
        tools: customTools,
      );

      final result = await agent.runRoundtableOnboarding(
        familyContacts: [
          {'name': 'Papá', 'phone': '+34600111222'},
        ],
        scanDurationSeconds: 0,
      );

      expect(result.success, isTrue);
      expect(agent.eventLogs.any((e) => e.stepName.contains('AUTO_REPARACION') || e.status == AgentStepStatus.retryingSelfHealing), isTrue);
      expect(customBridge.obexCallCount, greaterThan(1));
    });

    test('Self-Healing: Si OBEX falla completamente, recurre a comandos AT por puerto serie', () async {
      final failObexBridge = MockNativeSmsBridge();
      failObexBridge.shouldObexSucceed = false; // OBEX siempre rechaza
      failObexBridge.shouldAtSucceed = true;     // Comandos AT tienen éxito

      final tools = BtTools(nativeBridge: failObexBridge);
      final agent = AgentService(
        config: AiConfig(provider: AiProvider.localRules),
        tools: tools,
      );

      final result = await agent.runRoundtableOnboarding(
        familyContacts: [
          {'name': 'Mama', 'phone': '+34600555666'},
        ],
        scanDurationSeconds: 0,
      );

      expect(result.success, isTrue);
      // Comprobar que se llamó a la inyección AT tras fallar OBEX
      expect(failObexBridge.atCallCount, greaterThan(0));
      expect(agent.eventLogs.any((e) => e.stepName == 'FALLBACK_AT_COMMANDS'), isTrue);
    });
  });

  group('Fase 4: MediaTranslator (Paso 4.3 - Traductor Multimedia)', () {
    late MediaTranslator translator;

    setUp(() {
      translator = MediaTranslator(config: AiConfig(provider: AiProvider.localRules));
    });

    test('Traduce foto con pie de foto al formato estricto de PLAN_MAESTRO', () async {
      final sms = await translator.translatePhotoToSms(
        groupName: 'Casa',
        senderName: 'Papa',
        imagePath: '/tmp/pizza.jpg',
        caption: 'Imagen de una pizza en la mesa del salon',
      );

      expect(sms, equals('[Casa] Papa (Foto): Imagen de una pizza en la mesa del salon'));
    });

    test('Sanitiza caracteres españoles, tildes y emojis a GSM-7', () async {
      final sms = await translator.translatePhotoToSms(
        groupName: 'Familia Gómez',
        senderName: 'Mamá',
        imagePath: '/tmp/paella.jpg',
        caption: '¡Qué rica paella! 🥘',
      );

      // Verificamos que se eliminan tildes, símbolos no GSM-7 y emojis
      expect(sms, contains('[Familia Gomez] Mama (Foto):'));
      expect(sms, isNot(contains('á')));
      expect(sms, isNot(contains('ó')));
      expect(sms, isNot(contains('🥘')));
    });

    test('Traduce nota de voz al formato estricto con tag (Audio)', () async {
      final sms = await translator.translateAudioToSms(
        groupName: 'Casa',
        senderName: 'Papa',
        audioPath: '/tmp/nota.mp3',
        fallbackText: 'Llego a casa en 10 minutos',
      );

      expect(sms, equals('[Casa] Papa (Audio): Llego a casa en 10 minutos'));
    });

    test('Ajusta el texto largo para evitar exceder el límite SMS de 1 segmento', () {
      final longText = 'A' * 200;
      final formatted = translator.formatSms(
        groupName: 'Casa',
        senderName: 'Papa',
        tag: 'Foto',
        content: longText,
      );

      // 1 segmento = 160 septetos GSM-7 (los corchetes del prefijo cuentan doble)
      expect(UsmsCodec.gsm7Length(formatted), lessThanOrEqualTo(UsmsCodec.singleSmsLimit));
      expect(formatted, endsWith('...'));
      expect(formatted, endsWith('...'));
    });
  });

  group('Fase 4: RoundtableScreen Widget UI', () {
    testWidgets('Renderiza el botón de Configurar Familia y diálogo de ajustes', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final mockBridge = MockNativeSmsBridge();
      final agent = AgentService(
        config: AiConfig(provider: AiProvider.localRules),
        tools: BtTools(nativeBridge: mockBridge),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: RoundtableScreen(
            nativeBridge: mockBridge,
            agentService: agent,
            scanDurationSeconds: 0,
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('Mesa Redonda Familiar'), findsOneWidget);
      expect(find.text('Configurar Familia'), findsOneWidget);
      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);

      // Pulsar botón de ajustes de IA
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();

      expect(find.text('Ajustes del Asistente IA'), findsOneWidget);
      expect(find.text('Guardar'), findsOneWidget);

      // Cerrar diálogo
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      // Pulsar botón central "Configurar Familia"
      await tester.tap(find.text('Configurar Familia'));
      for (int i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('Nokia 3310').evaluate().isNotEmpty) {
          break;
        }
      }

      // Debe mostrar los dispositivos encontrados
      expect(find.text('Nokia 3310'), findsOneWidget);
      expect(find.text('Nivel 1'), findsOneWidget);
      expect(find.text('iPhone de Mama'), findsOneWidget);
      expect(find.text('Aviso de Topología Familiar:'), findsOneWidget);
    });
  });
}
