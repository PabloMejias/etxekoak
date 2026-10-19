import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/database/models/group_model.dart';
import 'package:family_mesh/core/database/models/node_model.dart';
import 'package:family_mesh/core/protocol/usms_codec.dart';
import 'package:family_mesh/core/protocol/usms_router.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Fase 2 - Pruebas de UsmsCodec (GSM-7 y Formateo)', () {
    test('Sanitización de emojis a representaciones de texto ASCII legibles', () {
      const input = 'Hola papa ❤️ 👍 nos vemos en 🏠 para comer 🍕';
      final output = UsmsCodec.sanitizeToGsm7(input);

      expect(output, contains('<3'));
      expect(output, contains('(OK)'));
      expect(output, contains('[Casa]'));
      expect(output, contains('[Pizza]'));
      expect(output, 'Hola papa <3 (OK) nos vemos en [Casa] para comer [Pizza]');
    });

    test('Conserva los caracteres españoles que sí son GSM-7 y quita solo las tildes que no lo son', () {
      const input = '¿Dónde estás? ¡Mamá dijo que salgamos rápido! Ñoño, pingüino, café';
      final output = UsmsCodec.sanitizeToGsm7(input);

      expect(output, '¿Donde estas? ¡Mama dijo que salgamos rapido! Ñoño, pingüino, café');
      // Todos los caracteres deben pertenecer al alfabeto GSM-7
      for (final rune in output.runes) {
        expect(UsmsCodec.isGsm7Char(rune), isTrue, reason: String.fromCharCode(rune));
      }
    });

    test('Emojis con tono de piel o sin selector de variación se traducen limpios', () {
      expect(UsmsCodec.sanitizeToGsm7('Vale 👍🏽'), 'Vale (OK)');
      expect(UsmsCodec.sanitizeToGsm7('Te quiero ❤'), 'Te quiero <3');
      expect(UsmsCodec.sanitizeToGsm7('Hola `papa`'), "Hola 'papa'");
    });

    test('Los caracteres de extensión GSM-7 ([ ] { } ~ ^ | \\ €) cuentan doble', () {
      final count = UsmsCodec.calculateSegments('[Casa] Mama: Hola');
      expect(count.totalChars, 19); // 17 caracteres + 2 por los corchetes
      // 80 corchetes = 160 septetos -> cabe justo en 1 SMS; uno más ya son 2
      expect(UsmsCodec.calculateSegments('[' * 80).segments, 1);
      expect(UsmsCodec.calculateSegments('${'[' * 80}a').segments, 2);
    });

    test('Formateo de mensajes salientes hacia el dumbphone', () {
      final formatted = UsmsCodec.formatOutgoingMessage(
        groupName: 'Casa',
        senderName: 'Mama',
        messageText: '¿Llegaste bien al colegio? ❤️',
      );

      expect(formatted, '[Casa] Mama: ¿Llegaste bien al colegio? <3');
    });

    test('Cálculo de segmentos SMS para mensajes simples y concatenados', () {
      // 1. Mensaje corto (1 parte)
      final shortCount = UsmsCodec.calculateSegments('Hola hijo');
      expect(shortCount.segments, 1);
      expect(shortCount.totalChars, 9);
      expect(shortCount.remainingInCurrentSegment, 151);

      // 2. Mensaje largo > 160 caracteres (multipart)
      final longText = 'A' * 200;
      final longCount = UsmsCodec.calculateSegments(longText);
      expect(longCount.segments, 2); // 200 / 153 = 1.3 -> 2 partes
      expect(longCount.totalChars, 200);
      expect(longCount.remainingInCurrentSegment, 106); // 153 - (200 - 153) = 106
    });
  });

  group('Fase 2 - Pruebas de UsmsRouter (Enrutador Contextual Inteligente)', () {
    late Database db;
    late DatabaseService dbService;
    late HlcClock clock;
    late UsmsRouter router;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      clock = HlcClock(localNodeId: 'test_router_hub');
      router = UsmsRouter(dbService: dbService, clock: clock);

      final hlc = clock.now().pack();

      // Sembrar datos base: Hijo con Nokia, Padre con Android, Grupo "Casa" (código 1) y Grupo "Fútbol" (código f)
      await dbService.upsertNode(
        FamilyNode(
          id: 'child_lucas',
          name: 'Lucas',
          role: NodeRole.childDumbphone,
          model: 'Nokia 3310',
          capabilities: ['sms'],
          phone: '+34600111222',
          isApproved: true,
          updatedAtHlc: hlc,
        ),
      );

      await dbService.upsertNode(
        FamilyNode(
          id: 'parent_carlos',
          name: 'Carlos',
          role: NodeRole.parent,
          model: 'Pixel 7',
          capabilities: ['sms', 'ble'],
          phone: '+34611222333',
          isApproved: true,
          updatedAtHlc: hlc,
        ),
      );

      // Grupo 1: Casa (shortCode: "1")
      await dbService.upsertGroup(
        FamilyGroup(
          id: 'group_casa',
          name: 'Casa',
          memberNodeIds: ['child_lucas', 'parent_carlos'],
          shortCode: '1',
          updatedAtHlc: hlc,
        ),
      );

      // Grupo 2: Futbol (shortCode: "f")
      await dbService.upsertGroup(
        FamilyGroup(
          id: 'group_futbol',
          name: 'Futbol',
          memberNodeIds: ['child_lucas', 'parent_carlos'],
          shortCode: 'f',
          updatedAtHlc: hlc,
        ),
      );
    });

    tearDown(() async {
      await dbService.close();
    });

    test('Regla 1: Cortafuegos bloquea números no autorizados', () async {
      final result = await router.routeIncomingSms(
        senderPhone: '+34699999999', // Desconocido
        rawBody: 'Hola soy un extraño',
      );

      expect(result.type, UsmsRoutingType.blockedUnauthorized);
      expect(result.isAccepted, isFalse);
      expect(result.generatedMessage, isNull);
    });

    test('Regla 2: Detección de emergencia SOS', () async {
      // Probar variaciones comunes de auxilio desde teclado numérico
      final testCases = ['SOS', 'sos', '  SOS!  ', 'S.O.S', 's o s'];

      for (final text in testCases) {
        final result = await router.routeIncomingSms(
          senderPhone: '+34600111222',
          rawBody: text,
        );

        expect(result.type, UsmsRoutingType.emergencySos);
        expect(result.isAccepted, isTrue);
        expect(result.isSos, isTrue);
        expect(result.senderNode!.id, 'child_lucas');
        expect(result.generatedMessage, isNotNull);
        expect(result.generatedMessage!.text, contains('EMERGENCIA SOS'));
      }
    });

    test('Regla 2: Una "S" suelta (respuesta "sí") NO dispara una falsa alarma SOS', () async {
      for (final text in ['S', 's', 'Si', 'Sí']) {
        final result = await router.routeIncomingSms(senderPhone: '+34600111222', rawBody: text);
        expect(result.isSos, isFalse, reason: text);
        expect(result.type, isNot(UsmsRoutingType.emergencySos));
      }
    });

    test('Regla 3: Detección de prefijo explícito (shortCode de grupo)', () async {
      // 1. Enviar al grupo "Casa" usando prefijo "1"
      final res1 = await router.routeIncomingSms(
        senderPhone: '+34600111222',
        rawBody: '1 Ya he terminado los deberes',
      );

      expect(res1.type, UsmsRoutingType.explicitPrefix);
      expect(res1.isAccepted, isTrue);
      expect(res1.targetGroup!.id, 'group_casa');
      expect(res1.cleanText, 'Ya he terminado los deberes');

      // 2. Enviar al grupo "Futbol" usando prefijo "f:"
      final res2 = await router.routeIncomingSms(
        senderPhone: '+34600111222',
        rawBody: 'f: El partido empieza a las 5',
      );

      expect(res2.type, UsmsRoutingType.explicitPrefix);
      expect(res2.isAccepted, isTrue);
      expect(res2.targetGroup!.id, 'group_futbol');
      expect(res2.cleanText, 'El partido empieza a las 5');

      // Verificar que los mensajes están guardados en BD
      final msgsFutbol = await dbService.getMessagesForGroup('group_futbol');
      expect(msgsFutbol.length, 1);
      expect(msgsFutbol.first.text, 'El partido empieza a las 5');
    });

    test('Regla 4: Ventana de Contexto Implícito (Respuesta natural sin prefijos)', () async {
      // Simulamos que el último grupo que le escribió al niño Lucas fue "Futbol"
      final hlcContext = clock.now().pack();
      await dbService.updateSmsContext(
        childPhone: '+34600111222',
        childNodeId: 'child_lucas',
        groupId: 'group_futbol',
        senderId: 'parent_carlos',
        updatedAtHlc: hlcContext,
      );

      // Ahora el niño Lucas responde solo: "Vale, ya salgo para el campo" (sin prefijo "f")
      final result = await router.routeIncomingSms(
        senderPhone: '+34600111222',
        rawBody: 'Vale, ya salgo para el campo',
      );

      // Debe enrutarse automáticamente a "Futbol"
      expect(result.type, UsmsRoutingType.implicitContext);
      expect(result.isAccepted, isTrue);
      expect(result.targetGroup!.id, 'group_futbol');
      expect(result.cleanText, 'Vale, ya salgo para el campo');

      final msgs = await dbService.getMessagesForGroup('group_futbol');
      expect(msgs.any((m) => m.text == 'Vale, ya salgo para el campo'), isTrue);
    });

    test('Fallback: Si no hay contexto previo se asigna al grupo principal', () async {
      // El niño escribe sin contexto previo
      final result = await router.routeIncomingSms(
        senderPhone: '+34600111222',
        rawBody: 'Hola familia',
      );

      expect(result.type, UsmsRoutingType.defaultFallback);
      expect(result.isAccepted, isTrue);
      expect(result.targetGroup!.name, 'Casa');
    });
  });
}
