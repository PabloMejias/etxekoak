import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/database/models/group_model.dart';
import 'package:family_mesh/core/database/models/node_model.dart';
import 'package:family_mesh/core/native_bridge/native_sms_bridge.dart';
import 'package:family_mesh/core/p2p_network/hub_server.dart';
import 'package:family_mesh/core/p2p_network/mdns_discovery.dart';
import 'package:family_mesh/core/p2p_network/network_models.dart';
import 'package:family_mesh/core/security/security_service.dart';

class MockNativeBridgeForSecurity extends NativeSmsBridge {
  MockNativeBridgeForSecurity() : super.custom();
  @override
  Future<SmsSendResult> sendSms({required String phoneNumber, required String messageText}) async {
    return const SmsSendResult(success: true, partsCount: 1);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    HttpOverrides.global = null; // Permite llamadas HTTP y WebSockets locales
  });

  group('Seguridad 1: Hashing Criptográfico y Comparación en Tiempo Constante', () {
    test('hashPin genera hash SHA-256 determinista con salt', () {
      final hash1 = SecurityService.hashPin('1234');
      final hash2 = SecurityService.hashPin('1234');
      final hashOther = SecurityService.hashPin('5678');

      expect(hash1.length, 64);
      expect(hash1, equals(hash2));
      expect(hash1, isNot(equals(hashOther)));
    });

    test('verifyPin valida PIN en texto plano y contra hash SHA-256', () {
      const pin = '4321';
      final hash = SecurityService.hashPin(pin);

      // Verificación directa
      expect(SecurityService.verifyPin(enteredPin: '4321', storedPinOrHash: pin), isTrue);
      expect(SecurityService.verifyPin(enteredPin: '0000', storedPinOrHash: pin), isFalse);

      // Verificación contra hash
      expect(SecurityService.verifyPin(enteredPin: '4321', storedPinOrHash: hash), isTrue);
      expect(SecurityService.verifyPin(enteredPin: '9999', storedPinOrHash: hash), isFalse);
    });

    test('fixedTimeEquals compara cadenas en tiempo constante', () {
      expect(SecurityService.fixedTimeEquals('secreto', 'secreto'), isTrue);
      expect(SecurityService.fixedTimeEquals('secreto', 'secreto1'), isFalse);
      expect(SecurityService.fixedTimeEquals('a', 'b'), isFalse);
    });
  });

  group('Seguridad 2: Defensa contra Fuerza Bruta (Rate Limiting y Lockout)', () {
    late SecurityService sec;

    setUp(() {
      sec = SecurityService();
      sec.resetAttempts();
    });

    test('Bloqueo temporal tras 3 y 5 intentos fallidos consecutivos', () {
      expect(sec.isLockedOut, isFalse);

      sec.recordFailedAttempt();
      sec.recordFailedAttempt();
      expect(sec.failedAttempts, 2);
      expect(sec.isLockedOut, isFalse);

      // 3er intento -> Bloqueo de 30 segundos
      sec.recordFailedAttempt();
      expect(sec.failedAttempts, 3);
      expect(sec.isLockedOut, isTrue);
      expect(sec.remainingLockoutSeconds, greaterThan(0));
      expect(sec.remainingLockoutSeconds, lessThanOrEqualTo(30));

      // 5to intento -> Bloqueo de 60 segundos
      sec.recordFailedAttempt();
      sec.recordFailedAttempt();
      expect(sec.failedAttempts, 5);
      expect(sec.isLockedOut, isTrue);
      expect(sec.remainingLockoutSeconds, greaterThan(30));
      expect(sec.remainingLockoutSeconds, lessThanOrEqualTo(60));

      // Desbloqueo exitoso resetea contador
      sec.resetAttempts();
      expect(sec.failedAttempts, 0);
      expect(sec.isLockedOut, isFalse);
      expect(sec.remainingLockoutSeconds, 0);
    });
  });

  group('Seguridad 3: Sanitización Anti-XSS y Control de Carga en Micro-Web', () {
    test('sanitizeHtml neutraliza inyecciones XSS y caracteres peligrosos', () {
      const malicious = '<script>alert("XSS")</script>&<img src=x onerror=steal()>';
      final sanitized = SecurityService.sanitizeHtml(malicious);

      expect(sanitized.contains('<script>'), isFalse);
      expect(sanitized.contains('</script>'), isFalse);
      expect(sanitized.contains('&lt;script&gt;'), isTrue);
      expect(sanitized.contains('&quot;XSS&quot;'), isTrue);
      expect(sanitized.contains('&lt;img'), isTrue);
    });

    test('sanitizeAndTruncateText elimina caracteres de control y trunca desbordamientos', () {
      final longText = 'A' * 600;
      final truncated = SecurityService.sanitizeAndTruncateText(longText, maxLength: 500);

      expect(truncated.length, 500);

      // Caracteres nulos y de control eliminados
      final withNullBytes = 'Hola\x00\x07Mundo';
      final clean = SecurityService.sanitizeAndTruncateText(withNullBytes);
      expect(clean, 'HolaMundo');
    });
  });

  group('Seguridad 4: Integridad Criptográfica de Mensajes P2P (HMAC-SHA256)', () {
    const familyKey = 'ClaveFamiliarSuperSecreta2026';

    test('P2PEnvelope firmado valida con clave correcta y rechaza si es adulterado', () {
      final original = P2PEnvelope(
        type: P2PMessageType.chatMessage,
        senderNodeId: 'node_papa',
        payload: {'texto': 'Hola familia'},
      );

      final signed = original.signed(familyKey);
      expect(signed.signature, isNotNull);
      expect(signed.isValidSignature(familyKey), isTrue);

      // Clave incorrecta -> Rechazado
      expect(signed.isValidSignature('ClaveInvalida'), isFalse);

      // Payload adulterado en tránsito -> Rechazado
      final tampered = P2PEnvelope(
        id: signed.id,
        type: signed.type,
        senderNodeId: signed.senderNodeId,
        timestamp: signed.timestamp,
        payload: {'texto': 'Hola familia (ADULTERADO)'},
        signature: signed.signature,
      );
      expect(tampered.isValidSignature(familyKey), isFalse);
    });
  });

  group('Seguridad 5: Servidor Hub P2P - Rechazo de Nodos no Autorizados y Protección DoS', () {
    late Database db;
    late DatabaseService dbService;
    late HlcClock clock;
    late HubServer hubServer;
    late LocalDiscoveryService discoveryService;
    late MockNativeBridgeForSecurity mockBridge;
    const int testPort = 8799;

    setUp(() async {
      HttpOverrides.global = null;
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      clock = HlcClock(localNodeId: 'hub_security_test');
      discoveryService = LocalDiscoveryService();
      mockBridge = MockNativeBridgeForSecurity();

      // Crear grupo familiar inicial
      final group = FamilyGroup(
        id: 'group_seguro',
        name: 'Familia Segura',
        memberNodeIds: const ['node_hijo_aprobado'],
        updatedAtHlc: clock.now().pack(),
      );
      await dbService.upsertGroup(group);

      // Nodo 1: Hijo autorizado
      await dbService.upsertNode(FamilyNode(
        id: 'node_hijo_aprobado',
        name: 'Lucas',
        role: NodeRole.childDumbphone,
        model: 'Nokia',
        capabilities: const ['sms'],
        phone: '+34600111222',
        isApproved: true,
        updatedAtHlc: clock.now().pack(),
      ));

      // Nodo 2: Dispositivo bloqueado por cortafuegos
      await dbService.upsertNode(FamilyNode(
        id: 'node_intruso_bloqueado',
        name: 'Intruso',
        role: NodeRole.parent,
        model: 'Unknown',
        capabilities: const ['p2p'],
        phone: '+34699000111',
        isApproved: false, // BLOQUEADO
        updatedAtHlc: clock.now().pack(),
      ));

      hubServer = HubServer(
        port: testPort,
        hubNodeId: 'hub_security_test',
        hubName: 'Hub Central',
        hasSim: true,
        dbService: dbService,
        discoveryService: discoveryService,
        nativeBridge: mockBridge,
        clock: clock,
      );

      await hubServer.start();
    });

    tearDown(() async {
      await hubServer.stop();
      await db.close();
    });

    test('POST /send con payload superior a 16KB es rechazado con 413 Payload Too Large', () async {
      final res = await http.post(
        Uri.parse('http://127.0.0.1:$testPort/send'),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: 'message=${'B' * 32000}&sender=Hacker',
      );

      expect(res.statusCode, HttpStatus.requestEntityTooLarge);
      expect(res.body, contains('superior al límite permitido'));
    });

    test('POST /send sanitiza inyecciones XSS en el almacenamiento y respuesta', () async {
      const xssPayload = '<script>alert(1)</script>';
      final res = await http.post(
        Uri.parse('http://127.0.0.1:$testPort/send'),
        body: {
          ...Uri.splitQueryString(hubServer.webAccessPath('node_hijo_aprobado').substring(2)),
          'message': xssPayload,
          'group_id': 'group_seguro',
        },
      );

      expect(res.statusCode, HttpStatus.ok);

      // La respuesta HTML debe contener el texto escapado, nunca la etiqueta cruda
      expect(res.body.contains('<script>alert(1)</script>'), isFalse);
      expect(res.body.contains(SecurityService.sanitizeHtml(xssPayload)), isTrue);

      // En la base de datos se almacena limpio
      final msgs = await dbService.getMessagesForGroup('group_seguro');
      expect(msgs.any((m) => m.text == xssPayload), isTrue);

      // La vista GET /chat también escapa las etiquetas
      final chatRes = await http.get(
          Uri.parse('http://127.0.0.1:$testPort/chat?${hubServer.webAccessPath('node_hijo_aprobado').substring(2)}'));
      expect(chatRes.statusCode, HttpStatus.ok);
      expect(chatRes.body.contains('<script>alert(1)</script>'), isFalse);
      expect(chatRes.body.contains(SecurityService.sanitizeHtml(xssPayload)), isTrue);
    });

    test('WebSocket Handshake rechaza conexiones de nodos con isApproved == false', () async {
      final ws = await WebSocket.connect('ws://127.0.0.1:$testPort/ws');
      final completer = Completer<String>();
      ws.listen((data) {
        if (!completer.isCompleted) {
          completer.complete(data as String);
        }
      });

      // Intentar handshake desde el nodo bloqueado
      final handshakeEnvelope = P2PEnvelope(
        type: P2PMessageType.handshake,
        senderNodeId: 'node_intruso_bloqueado',
        payload: {'name': 'Intruso', 'role': 'parent'},
      ).encode();

      ws.add(handshakeEnvelope);

      final responseStr = await completer.future.timeout(const Duration(seconds: 3));
      final responseEnv = P2PEnvelope.tryDecode(responseStr);

      expect(responseEnv, isNotNull);
      expect(responseEnv!.type, P2PMessageType.error);
      expect(responseEnv.payload['code'], 'UNAUTHORIZED_NODE');
      expect(responseEnv.payload['message'], contains('Cortafuegos'));

      // Verificar que el socket fue cerrado por violación de políticas
      await ws.done;
      expect(ws.closeCode, WebSocketStatus.policyViolation);
    });
  });
}
