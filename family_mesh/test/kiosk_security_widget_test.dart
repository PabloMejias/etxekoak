import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:family_mesh/core/database/database_service.dart';
import 'package:family_mesh/core/database/hlc.dart';
import 'package:family_mesh/core/native_bridge/native_sms_bridge.dart';
import 'package:family_mesh/core/security/security_service.dart';
import 'package:family_mesh/features/child_kiosk/child_kiosk_screen.dart';

class MockNativeBridgeForKioskSecurity extends NativeSmsBridge {
  MockNativeBridgeForKioskSecurity() : super.custom();

  bool kioskEnabled = false;

  @override
  Future<bool> enableKioskMode() async => kioskEnabled = true;

  @override
  Future<bool> disableKioskMode() async {
    kioskEnabled = false;
    return true;
  }
  @override
  Future<SmsSendResult> sendSms({required String phoneNumber, required String messageText}) async {
    return const SmsSendResult(success: true, partsCount: 1);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Seguridad Kiosco: Interfaz de Control Parental con Bloqueo de Fuerza Bruta', () {
    late Database db;
    late DatabaseService dbService;
    late HlcClock clock;
    late MockNativeBridgeForKioskSecurity mockBridge;

    setUp(() async {
      SecurityService().resetAttempts();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await DatabaseService.createSchema(db);
      dbService = DatabaseService();
      dbService.setDatabaseForTesting(db);
      clock = HlcClock(localNodeId: 'node_child_kiosk');
      mockBridge = MockNativeBridgeForKioskSecurity();
    });

    tearDown(() async {
      SecurityService().resetAttempts();
      await db.close();
    });

    testWidgets('3 intentos erróneos de PIN activan el bloqueo temporal', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ChildKioskScreen(
            dbService: dbService,
            nativeBridge: mockBridge,
            clock: clock,
            childName: 'Lucas',
            parentalPin: '1234',
            initialGroups: const [],
            initialFamilyNodes: const [],
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Abrir diálogo de PIN
      await tester.tap(find.byIcon(Icons.lock_outline_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Control Parental'), findsOneWidget);

      // Intento 1 fallido
      await tester.enterText(find.byType(TextField), '0001');
      await tester.tap(find.text('Desbloquear'));
      await tester.pump();
      expect(find.text('PIN incorrecto'), findsOneWidget);

      // Intento 2 fallido
      await tester.enterText(find.byType(TextField), '0002');
      await tester.tap(find.text('Desbloquear'));
      await tester.pump();
      expect(find.text('PIN incorrecto'), findsOneWidget);

      // Intento 3 fallido -> Activa el bloqueo temporal
      await tester.enterText(find.byType(TextField), '0003');
      await tester.tap(find.text('Desbloquear'));
      await tester.pump();

      // Debe aparecer el aviso de bloqueo temporal por seguridad
      expect(find.textContaining('Bloqueado por seguridad'), findsOneWidget);
      expect(SecurityService().isLockedOut, isTrue);

      // El botón de Desbloquear queda inhabilitado
      final unlockButton = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Desbloquear'),
      );
      expect(unlockButton.onPressed, isNull);
    });
  });
}
