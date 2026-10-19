import 'package:uuid/uuid.dart';

import '../database/database_service.dart';
import '../database/hlc.dart';
import '../database/models/group_model.dart';
import '../database/models/message_model.dart';
import '../database/models/node_model.dart';
import 'usms_codec.dart';

/// Tipos de resolución del enrutador contextual uSMS
class UsmsRoutingType {
  /// Bloqueado: Remitente no autorizado en la lista blanca
  static const String blockedUnauthorized = 'blocked_unauthorized';

  /// Alerta de Emergencia: Mensaje SOS activado por el niño
  static const String emergencySos = 'emergency_sos';

  /// Enrutamiento Explícito: El niño usó un prefijo directo (ej. "1 Hola", "casa: Voy")
  static const String explicitPrefix = 'explicit_prefix';

  /// Enrutamiento Implícito: Respuesta natural enrutada según la última conversación recibida
  static const String implicitContext = 'implicit_context';

  /// Enrutamiento por Defecto: Fallback al grupo principal al no haber contexto previo
  static const String defaultFallback = 'default_fallback';
}

/// Resultado estructurado tras procesar un SMS entrante
class UsmsRoutingResult {
  final String type;
  final bool isAccepted;
  final bool isSos;
  final FamilyNode? senderNode;
  final FamilyGroup? targetGroup;
  final String cleanText;
  final FamilyMessage? generatedMessage;
  final String? matchedPrefix;
  final String? reason;

  const UsmsRoutingResult({
    required this.type,
    required this.isAccepted,
    this.isSos = false,
    this.senderNode,
    this.targetGroup,
    required this.cleanText,
    this.generatedMessage,
    this.matchedPrefix,
    this.reason,
  });

  @override
  String toString() {
    return 'UsmsRoutingResult(tipo: $type, aceptado: $isAccepted, sos: $isSos, remitente: ${senderNode?.name}, grupo: ${targetGroup?.name}, texto: "$cleanText")';
  }
}

/// Enrutador Contextual Inteligente uSMS
/// Permite que terminales dumbphone/Nokia con solo SMS interactúen con múltiples
/// grupos y chats sin complejidad técnica.
class UsmsRouter {
  final DatabaseService _dbService;
  final HlcClock _clock;
  final Uuid _uuid;

  UsmsRouter({
    DatabaseService? dbService,
    HlcClock? clock,
    Uuid? uuid,
  })  : _dbService = dbService ?? DatabaseService(),
        _clock = clock ?? HlcClock(localNodeId: 'usms_router'),
        _uuid = uuid ?? const Uuid();

  /// Procesa y enruta un SMS entrante aplicando las 4 reglas del protocolo uSMS
  Future<UsmsRoutingResult> routeIncomingSms({
    required String senderPhone,
    required String rawBody,
    int? timestampMillis,
  }) async {
    // -------------------------------------------------------------------------
    // REGLA 1: FILTRO DE LISTA BLANCA (CORTAFUEGOS)
    // -------------------------------------------------------------------------
    final senderNode = await _dbService.findNodeByPhone(senderPhone);
    if (senderNode == null || !senderNode.isApproved) {
      return UsmsRoutingResult(
        type: UsmsRoutingType.blockedUnauthorized,
        isAccepted: false,
        cleanText: rawBody,
        reason: 'Número de remitente ($senderPhone) no está registrado o no está autorizado en la red familiar.',
      );
    }

    // Sanitizar texto entrante a GSM-7
    final sanitizedText = UsmsCodec.sanitizeToGsm7(rawBody).trim();

    // -------------------------------------------------------------------------
    // REGLA 2: DETECCIÓN DE SOS (EMERGENCIA)
    // -------------------------------------------------------------------------
    // Solo "SOS" (admite "sos", "S.O.S", "SOS!!"). Una "S" suelta NO cuenta:
    // muchos niños responden "S" queriendo decir "sí".
    final normalizedForSos = sanitizedText.toUpperCase().replaceAll(RegExp(r'[\!\.\,\;\:\s]'), '');
    if (normalizedForSos == 'SOS') {
      final hlc = _clock.now().pack();

      // Encontrar el grupo principal (o primer grupo familiar)
      final allGroups = await _dbService.getAllGroups();
      final targetGroup = allGroups.isNotEmpty ? allGroups.first : null;

      final sosMessage = FamilyMessage(
        id: _uuid.v4(),
        groupId: targetGroup?.id ?? 'emergency_global',
        senderId: senderNode.id,
        text: '🚨 [EMERGENCIA SOS] El hijo ${senderNode.name} (${senderNode.phone}) ha enviado señal de auxilio.',
        timestampHlc: hlc,
        deliveryStatus: MessageDeliveryStatus.deliveredP2p,
        rawSmsOrigin: senderPhone,
      );

      if (targetGroup != null) {
        await _dbService.insertMessage(sosMessage);
      }

      return UsmsRoutingResult(
        type: UsmsRoutingType.emergencySos,
        isAccepted: true,
        isSos: true,
        senderNode: senderNode,
        targetGroup: targetGroup,
        cleanText: sosMessage.text,
        generatedMessage: sosMessage,
        reason: 'Alerta SOS disparada con éxito.',
      );
    }

    // -------------------------------------------------------------------------
    // REGLA 3: DETECCIÓN DE PREFIJO EXPLÍCITO (EJ. "1 Hola", "f: Voy", "casa Llegue")
    // -------------------------------------------------------------------------
    final prefixMatch = RegExp(r'^([0-9a-zA-ZñÑ]{1,6})[:\s\-\.](.*)$').firstMatch(sanitizedText);
    if (prefixMatch != null) {
      final candidatePrefix = prefixMatch.group(1)?.toLowerCase().trim() ?? '';
      final candidateBody = prefixMatch.group(2)?.trim() ?? '';

      if (candidatePrefix.isNotEmpty && candidateBody.isNotEmpty) {
        final matchedGroup = await _dbService.findGroupByShortCode(candidatePrefix);

        if (matchedGroup != null) {
          final hlc = _clock.now().pack();

          final message = FamilyMessage(
            id: _uuid.v4(),
            groupId: matchedGroup.id,
            senderId: senderNode.id,
            text: candidateBody,
            timestampHlc: hlc,
            deliveryStatus: MessageDeliveryStatus.deliveredP2p,
            rawSmsOrigin: senderPhone,
          );

          await _dbService.insertMessage(message);

          // Actualizar la ventana de contexto para este niño
          await _dbService.updateSmsContext(
            childPhone: senderNode.phone,
            childNodeId: senderNode.id,
            groupId: matchedGroup.id,
            senderId: senderNode.id,
            updatedAtHlc: hlc,
          );

          return UsmsRoutingResult(
            type: UsmsRoutingType.explicitPrefix,
            isAccepted: true,
            senderNode: senderNode,
            targetGroup: matchedGroup,
            cleanText: candidateBody,
            generatedMessage: message,
            matchedPrefix: candidatePrefix,
            reason: 'Enrutado por atajo explícito "$candidatePrefix" al grupo ${matchedGroup.name}.',
          );
        }
      }
    }

    // -------------------------------------------------------------------------
    // REGLA 4: VENTANA DE CONTEXTO IMPLÍCITO (RESPUESTA NATURAL SIN PREFIJOS)
    // -------------------------------------------------------------------------
    final contextWindow = await _dbService.getSmsContextForPhone(senderPhone);
    FamilyGroup? targetGroup;

    if (contextWindow != null) {
      targetGroup = await _dbService.getGroupById(contextWindow.lastGroupId);
    }

    // Si hay contexto válido con un grupo existente
    if (targetGroup != null) {
      final hlc = _clock.now().pack();

      final message = FamilyMessage(
        id: _uuid.v4(),
        groupId: targetGroup.id,
        senderId: senderNode.id,
        text: sanitizedText,
        timestampHlc: hlc,
        deliveryStatus: MessageDeliveryStatus.deliveredP2p,
        rawSmsOrigin: senderPhone,
      );

      await _dbService.insertMessage(message);

      // Refrescar ventana de contexto
      await _dbService.updateSmsContext(
        childPhone: senderNode.phone,
        childNodeId: senderNode.id,
        groupId: targetGroup.id,
        senderId: senderNode.id,
        updatedAtHlc: hlc,
      );

      return UsmsRoutingResult(
        type: UsmsRoutingType.implicitContext,
        isAccepted: true,
        senderNode: senderNode,
        targetGroup: targetGroup,
        cleanText: sanitizedText,
        generatedMessage: message,
        reason: 'Enrutado por ventana de contexto implícito al grupo ${targetGroup.name}.',
      );
    }

    // -------------------------------------------------------------------------
    // FALLBACK FINAL: Asignar al primer grupo disponible de la familia
    // -------------------------------------------------------------------------
    final allGroups = await _dbService.getAllGroups();
    final fallbackGroup = allGroups.isNotEmpty ? allGroups.first : null;

    if (fallbackGroup != null) {
      final hlc = _clock.now().pack();

      final message = FamilyMessage(
        id: _uuid.v4(),
        groupId: fallbackGroup.id,
        senderId: senderNode.id,
        text: sanitizedText,
        timestampHlc: hlc,
        deliveryStatus: MessageDeliveryStatus.deliveredP2p,
        rawSmsOrigin: senderPhone,
      );

      await _dbService.insertMessage(message);

      await _dbService.updateSmsContext(
        childPhone: senderNode.phone,
        childNodeId: senderNode.id,
        groupId: fallbackGroup.id,
        senderId: senderNode.id,
        updatedAtHlc: hlc,
      );

      return UsmsRoutingResult(
        type: UsmsRoutingType.defaultFallback,
        isAccepted: true,
        senderNode: senderNode,
        targetGroup: fallbackGroup,
        cleanText: sanitizedText,
        generatedMessage: message,
        reason: 'Sin contexto previo: Enrutado al grupo familiar principal ${fallbackGroup.name}.',
      );
    }

    // Si ni siquiera hay grupos creados
    return UsmsRoutingResult(
      type: UsmsRoutingType.defaultFallback,
      isAccepted: false,
      senderNode: senderNode,
      cleanText: sanitizedText,
      reason: 'No hay grupos familiares registrados para entregar el mensaje.',
    );
  }
}
