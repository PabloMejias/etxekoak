import 'dart:convert';
import 'package:uuid/uuid.dart';

import '../security/security_service.dart';

/// Tipos de mensajes transmitidos por el protocolo P2P FamilyMesh
class P2PMessageType {
  static const String handshake = 'handshake';
  static const String handshakeAck = 'handshake_ack';
  static const String syncRequest = 'sync_request';
  static const String syncResponse = 'sync_response';
  static const String chatMessage = 'chat_message';
  static const String smsDispatch = 'sms_dispatch';
  static const String smsAck = 'sms_ack';
  /// El nodo con SIM confirma que ha recibido la orden y empieza a enviar
  static const String smsAccepted = 'sms_accepted';
  /// Un móvil de padre con SIM reenvía al Hub un SMS recibido de un hijo
  static const String smsInbound = 'sms_inbound';
  /// Subida de mensajes escritos sin conexión (cliente -> Hub)
  static const String syncPush = 'sync_push';
  static const String syncPushAck = 'sync_push_ack';
  /// Un padre modifica el directorio familiar (alta de contacto, lista blanca, grupos)
  static const String directoryUpdate = 'directory_update';
  static const String sosAlert = 'sos_alert';
  static const String hubStatus = 'hub_status';
  static const String ping = 'ping';
  static const String pong = 'pong';
  static const String error = 'error';
}

/// Envoltorio estándar para paquetes de red P2P (JSON Serializable) con soporte de firma criptográfica
class P2PEnvelope {
  final String id;
  final String type;
  final String senderNodeId;
  final String? targetNodeId;
  final int timestamp;
  final Map<String, dynamic> payload;
  final String? signature;

  P2PEnvelope({
    String? id,
    required this.type,
    required this.senderNodeId,
    this.targetNodeId,
    int? timestamp,
    this.payload = const {},
    this.signature,
  })  : id = id ?? const Uuid().v4(),
        timestamp = timestamp ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'type': type,
      'sender_node_id': senderNodeId,
      'target_node_id': targetNodeId,
      'timestamp': timestamp,
      'payload': payload,
      if (signature != null) 'signature': signature,
    };
  }

  factory P2PEnvelope.fromJson(Map<String, dynamic> json) {
    return P2PEnvelope(
      id: json['id'] as String?,
      type: json['type'] as String,
      senderNodeId: json['sender_node_id'] as String,
      targetNodeId: json['target_node_id'] as String?,
      timestamp: json['timestamp'] as int?,
      payload: (json['payload'] as Map<String, dynamic>?) ?? {},
      signature: json['signature'] as String?,
    );
  }

  /// Crea una copia del sobre firmada criptográficamente con HMAC-SHA256
  P2PEnvelope signed(String secretKey) {
    final rawData = '$id:$type:$senderNodeId:$timestamp:${jsonEncode(payload)}';
    final sig = SecurityService.generateHmacSignature(payload: rawData, secretKey: secretKey);
    return P2PEnvelope(
      id: id,
      type: type,
      senderNodeId: senderNodeId,
      targetNodeId: targetNodeId,
      timestamp: timestamp,
      payload: payload,
      signature: sig,
    );
  }

  /// Valida la autenticidad e integridad del sobre mediante su firma HMAC
  bool isValidSignature(String secretKey) {
    if (signature == null) return false;
    final rawData = '$id:$type:$senderNodeId:$timestamp:${jsonEncode(payload)}';
    return SecurityService.verifyHmacSignature(
      payload: rawData,
      signature: signature!,
      secretKey: secretKey,
    );
  }

  String encode() => jsonEncode(toJson());

  static P2PEnvelope? tryDecode(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is Map<String, dynamic>) {
        return P2PEnvelope.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }
}

/// Estado de un ticket de envío SMS en el Árbitro
enum SmsDispatchStatus {
  pending,
  assigned,
  /// El nodo asignado aceptó la orden; esperando el resultado real de la red móvil
  accepted,
  sent,
  failed,
  timeout,
}

/// Ticket de orden de envío de SMS gestionado por el Árbitro para evitar duplicados
class SmsDispatchTicket {
  final String ticketId;
  final String targetPhone;
  final String messageText;
  final String requestingNodeId;
  String? assignedNodeId;
  SmsDispatchStatus status;
  final int createdAt;
  int? assignedAt;
  int? completedAt;
  int retryCount;
  String? errorMessage;

  /// Nodos que ya intentaron este envío (no se les reasigna para evitar bucles)
  final Set<String> triedNodeIds;

  SmsDispatchTicket({
    String? ticketId,
    required this.targetPhone,
    required this.messageText,
    required this.requestingNodeId,
    this.assignedNodeId,
    this.status = SmsDispatchStatus.pending,
    int? createdAt,
    this.assignedAt,
    this.completedAt,
    this.retryCount = 0,
    this.errorMessage,
    Set<String>? triedNodeIds,
  })  : triedNodeIds = triedNodeIds ?? <String>{},
        ticketId = ticketId ?? const Uuid().v4(),
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson() {
    return {
      'ticket_id': ticketId,
      'target_phone': targetPhone,
      'message_text': messageText,
      'requesting_node_id': requestingNodeId,
      'assigned_node_id': assignedNodeId,
      'status': status.name,
      'created_at': createdAt,
      'assigned_at': assignedAt,
      'completed_at': completedAt,
      'retry_count': retryCount,
      'error_message': errorMessage,
    };
  }

  factory SmsDispatchTicket.fromJson(Map<String, dynamic> json) {
    return SmsDispatchTicket(
      ticketId: json['ticket_id'] as String,
      targetPhone: json['target_phone'] as String,
      messageText: json['message_text'] as String,
      requestingNodeId: json['requesting_node_id'] as String,
      assignedNodeId: json['assigned_node_id'] as String?,
      status: SmsDispatchStatus.values.firstWhere(
        (e) => e.name == json['status'],
        orElse: () => SmsDispatchStatus.pending,
      ),
      createdAt: json['created_at'] as int?,
      assignedAt: json['assigned_at'] as int?,
      completedAt: json['completed_at'] as int?,
      retryCount: (json['retry_count'] as int?) ?? 0,
      errorMessage: json['error_message'] as String?,
    );
  }
}

/// Información del Home Hub descubierto en la red local
class DiscoveredHub {
  final String hubId;
  final String hubName;
  final String ipAddress;
  final int port;
  final bool hasSim;
  final int lastSeen;

  const DiscoveredHub({
    required this.hubId,
    required this.hubName,
    required this.ipAddress,
    required this.port,
    this.hasSim = false,
    required this.lastSeen,
  });

  String get wsUrl => 'ws://$ipAddress:$port/ws';
  String get httpUrl => 'http://$ipAddress:$port';

  Map<String, dynamic> toJson() => {
        'hub_id': hubId,
        'hub_name': hubName,
        'ip_address': ipAddress,
        'port': port,
        'has_sim': hasSim,
        'last_seen': lastSeen,
      };

  factory DiscoveredHub.fromJson(Map<String, dynamic> json) => DiscoveredHub(
        hubId: json['hub_id'] as String,
        hubName: json['hub_name'] as String,
        ipAddress: json['ip_address'] as String,
        port: (json['port'] as int?) ?? 8765,
        hasSim: (json['has_sim'] as bool?) ?? false,
        lastSeen: (json['last_seen'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      );

  @override
  String toString() => 'DiscoveredHub($hubName @ $ipAddress:$port [SIM: $hasSim])';
}

/// Estado global del servidor Home Hub
class HubServerStatus {
  final bool isRunning;
  final String hubNodeId;
  final String hubName;
  final String? localIp;
  final int port;
  final int connectedClientsCount;
  final List<String> connectedNodeNames;
  final int totalMessagesRouted;
  final int totalSmsDispatched;
  final int activeSimNodesCount;
  final String? activeSmsPrimaryNode;

  const HubServerStatus({
    required this.isRunning,
    required this.hubNodeId,
    required this.hubName,
    this.localIp,
    required this.port,
    this.connectedClientsCount = 0,
    this.connectedNodeNames = const [],
    this.totalMessagesRouted = 0,
    this.totalSmsDispatched = 0,
    this.activeSimNodesCount = 0,
    this.activeSmsPrimaryNode,
  });
}
