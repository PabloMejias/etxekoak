import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:family_mesh/features/child_kiosk/child_kiosk_screen.dart';
import 'package:family_mesh/features/onboarding_roundtable/roundtable_screen.dart';
import 'package:family_mesh/features/parent_chat/parent_chat_screen.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets('RoundtableScreen renderiza correctamente', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: RoundtableScreen(),
      ),
    );
    expect(find.text('Mesa Redonda Familiar'), findsOneWidget);
    expect(find.text('Configurar Familia'), findsOneWidget);
  });

  testWidgets('ChildKioskScreen renderiza los 3 botones gigantes', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ChildKioskScreen(
          initialGroups: [],
          initialFamilyNodes: [],
        ),
      ),
    );
    expect(find.text('Chat Familiar'), findsOneWidget);
    expect(find.text('Llamar a Familia'), findsOneWidget);
    expect(find.text('Cámara'), findsOneWidget);
  });

  testWidgets('ParentChatScreen renderiza correctamente', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ParentChatScreen(
          initialGroups: [],
          initialNodes: [],
        ),
      ),
    );
    expect(find.text('Chats Familiares'), findsOneWidget);
  });
}
